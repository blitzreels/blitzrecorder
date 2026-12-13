#include "Companion.h"
#include <stdlib.h>
#include <string.h>

#if defined(_WIN32)
#define WIN32_LEAN_AND_MEAN
#include <winsock2.h>
#include <ws2tcpip.h>
#include <windows.h>
#include <iphlpapi.h>
typedef SOCKET Handle;
typedef int AddressSize;
#define BAD_SOCKET INVALID_SOCKET
#define SEND_FLAGS 0
#define CLOSE_SOCKET closesocket
#define SHUTDOWN_BOTH SD_BOTH

static BOOL CALLBACK start_winsock(PINIT_ONCE once, PVOID param, PVOID* out) {
    (void)once; (void)param; (void)out;
    WSADATA data;
    return WSAStartup(MAKEWORD(2, 2), &data) == 0;
}
static int initialize(void) {
    static INIT_ONCE ready = INIT_ONCE_STATIC_INIT;
    return InitOnceExecuteOnce(&ready, start_winsock, NULL, NULL);
}
static uint64_t ticks(void) { return GetTickCount64(); }
static int asynchronous(Handle fd, int enabled) {
    u_long mode = enabled ? 1 : 0;
    return ioctlsocket(fd, FIONBIO, &mode) == 0;
}
static int connecting(void) {
    int error = WSAGetLastError();
    return error == WSAEWOULDBLOCK || error == WSAEINPROGRESS;
}
#else
#include <unistd.h>
#include <errno.h>
#include <fcntl.h>
#include <poll.h>
#include <time.h>
#include <ifaddrs.h>
#include <sys/socket.h>
#include <sys/un.h>
#include <net/if.h>
#include <netinet/in.h>
#include <netinet/tcp.h>
#include <arpa/inet.h>
typedef int Handle;
typedef socklen_t AddressSize;
#define BAD_SOCKET (-1)
#ifdef MSG_NOSIGNAL
#define SEND_FLAGS MSG_NOSIGNAL
#else
#define SEND_FLAGS 0
#endif
#define CLOSE_SOCKET close
#define SHUTDOWN_BOTH SHUT_RDWR

static int initialize(void) { return 1; }
static uint64_t ticks(void) {
    struct timespec value;
    clock_gettime(CLOCK_MONOTONIC, &value);
    return (uint64_t)value.tv_sec * 1000 + value.tv_nsec / 1000000;
}
static int asynchronous(Handle fd, int enabled) {
    int flags = fcntl(fd, F_GETFL);
    return flags >= 0 && fcntl(fd, F_SETFL, enabled ? (flags | O_NONBLOCK) : (flags & ~O_NONBLOCK)) == 0;
}
static int connecting(void) { return errno == EINPROGRESS || errno == EAGAIN; }
#endif

struct BRPhoneStream {
    Handle fd;
};

static int ready(Handle fd, int write_mode, int timeout_ms) {
#if defined(_WIN32)
    struct timeval limit = {timeout_ms / 1000, (timeout_ms % 1000) * 1000};
    fd_set available, errors;
    FD_ZERO(&available);
    FD_SET(fd, &available);
    FD_ZERO(&errors);
    FD_SET(fd, &errors);
    int status = select(0, write_mode ? NULL : &available, write_mode ? &available : NULL, &errors, &limit);
    return status > 0 && FD_ISSET(fd, &errors) ? -1 : status;
#else
    struct pollfd watch = {fd, write_mode ? POLLOUT : POLLIN, 0};
    int status;
    do { status = poll(&watch, 1, timeout_ms); } while (status < 0 && errno == EINTR);
    return status;
#endif
}

static BRPhoneStream* dial(struct sockaddr* address, AddressSize length, int timeout_ms) {
    Handle fd = socket(address->sa_family, SOCK_STREAM, 0);
    if (fd == BAD_SOCKET) return NULL;
    int success = asynchronous(fd, 1);
    if (success && connect(fd, address, length) != 0) {
        int error = 0;
        AddressSize size = sizeof(error);
        success = connecting() && ready(fd, 1, timeout_ms) > 0
            && getsockopt(fd, SOL_SOCKET, SO_ERROR, (char*)&error, &size) == 0 && !error;
    }
    BRPhoneStream* stream = success && asynchronous(fd, 0) ? malloc(sizeof(*stream)) : NULL;
    if (!stream) { CLOSE_SOCKET(fd); return NULL; }
    int yes = 1;
    if (address->sa_family == AF_INET || address->sa_family == AF_INET6) {
        setsockopt(fd, IPPROTO_TCP, TCP_NODELAY, (const char*)&yes, sizeof(yes));
        setsockopt(fd, SOL_SOCKET, SO_KEEPALIVE, (const char*)&yes, sizeof(yes));
    }
#if defined(_WIN32)
    DWORD timeout = 8000;
#else
    fcntl(fd, F_SETFD, FD_CLOEXEC);
    struct timeval timeout = {8, 0};
#ifdef SO_NOSIGPIPE
    setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &yes, sizeof(yes));
#endif
#endif
    setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, (const char*)&timeout, sizeof(timeout));
    stream->fd = fd;
    return stream;
}

BRPhoneStream* br_phone_network(const char* host, uint16_t port, int timeout_ms) {
    if (!initialize() || !host || !port || timeout_ms < 1) return NULL;
    struct sockaddr_in address = {0};
    address.sin_family = AF_INET;
    address.sin_port = htons(port);
    if (inet_pton(AF_INET, host, &address.sin_addr) != 1) return NULL;
    return dial((struct sockaddr*)&address, sizeof(address), timeout_ms);
}

BRPhoneStream* br_phone_usb(void) {
#if defined(_WIN32)
    return br_phone_network("127.0.0.1", 27015, 750);
#else
    struct sockaddr_un address = {0};
    address.sun_family = AF_UNIX;
    memcpy(address.sun_path, "/var/run/usbmuxd", sizeof("/var/run/usbmuxd"));
    return dial((struct sockaddr*)&address, sizeof(address), 750);
#endif
}

int br_phone_send(BRPhoneStream* stream, const uint8_t* data, size_t count) {
    if (!stream || !data) return 0;
    while (count > 0) {
        int chunk = count > 1048576 ? 1048576 : (int)count;
        int sent = (int)send(stream->fd, (const char*)data, chunk, SEND_FLAGS);
#if !defined(_WIN32)
        if (sent < 0 && errno == EINTR) continue;
#endif
        if (sent <= 0) return 0;
        data += sent;
        count -= (size_t)sent;
    }
    return 1;
}

int br_phone_read(BRPhoneStream* stream, uint8_t* data, int count, int timeout_ms) {
    if (!stream || !data || count <= 0) return -1;
    int status = ready(stream->fd, 0, timeout_ms);
    if (status <= 0) return status == 0 ? -2 : -1;
    return (int)recv(stream->fd, (char*)data, count, 0);
}

void br_phone_interrupt(BRPhoneStream* stream) {
    if (stream) shutdown(stream->fd, SHUTDOWN_BOTH);
}

void br_phone_close(BRPhoneStream* stream) {
    if (!stream) return;
    CLOSE_SOCKET(stream->fd);
    free(stream);
}

static BRPhoneStream* loopback_stream(Handle fd) {
    BRPhoneStream* stream = (BRPhoneStream*)malloc(sizeof(BRPhoneStream));
    if (!stream) { CLOSE_SOCKET(fd); return NULL; }
    stream->fd = fd;
#if !defined(_WIN32)
    fcntl(fd, F_SETFD, FD_CLOEXEC);
#endif
#ifdef SO_NOSIGPIPE
    int yes = 1;
    setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &yes, sizeof(yes));
#endif
    return stream;
}

BRPhoneStream* br_reels_listener(uint16_t* port) {
    if (!port || !initialize()) return NULL;
    Handle fd = socket(AF_INET, SOCK_STREAM, IPPROTO_TCP);
    if (fd == BAD_SOCKET) return NULL;
#ifdef _WIN32
    BOOL yes = TRUE;
    if (setsockopt(fd, SOL_SOCKET, SO_EXCLUSIVEADDRUSE, (const char*)&yes, sizeof(yes))) {
        CLOSE_SOCKET(fd);
        return NULL;
    }
#endif
    struct sockaddr_in local = {0};
    local.sin_family = AF_INET;
    local.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
    AddressSize length = sizeof(local);
    if (bind(fd, (struct sockaddr*)&local, length) != 0 || listen(fd, 4) != 0 ||
        getsockname(fd, (struct sockaddr*)&local, &length) != 0 || !asynchronous(fd, 1)) {
        CLOSE_SOCKET(fd);
        return NULL;
    }
    *port = ntohs(local.sin_port);
    return loopback_stream(fd);
}

BRPhoneStream* br_reels_client(BRPhoneStream* listener, int timeout_ms) {
    if (!listener || ready(listener->fd, 0, timeout_ms) <= 0) return NULL;
    struct sockaddr_in peer = {0};
    AddressSize length = sizeof(peer);
    Handle fd = accept(listener->fd, (struct sockaddr*)&peer, &length);
    if (fd == BAD_SOCKET) return NULL;
    if (peer.sin_addr.s_addr != htonl(INADDR_LOOPBACK) || !asynchronous(fd, 1)) {
        CLOSE_SOCKET(fd);
        return NULL;
    }
    return loopback_stream(fd);
}

static void send_query(Handle fd, const uint8_t* bytes, int count, struct in_addr source) {
    struct sockaddr_in group = {0};
    group.sin_family = AF_INET;
    group.sin_port = htons(5353);
    if (inet_pton(AF_INET, "224.0.0.251", &group.sin_addr) != 1) return;
    if (setsockopt(fd, IPPROTO_IP, IP_MULTICAST_IF, (const char*)&source, sizeof(source)) != 0) return;
    sendto(fd, (const char*)bytes, count, 0, (struct sockaddr*)&group, sizeof(group));
}

static void query_interfaces(Handle fd, const uint8_t* bytes, int count) {
#if defined(_WIN32)
    ULONG length = 16384;
    IP_ADAPTER_ADDRESSES* list = malloc(length);
    if (!list) return;
    ULONG flags = GAA_FLAG_SKIP_ANYCAST | GAA_FLAG_SKIP_MULTICAST | GAA_FLAG_SKIP_DNS_SERVER;
    ULONG found = GetAdaptersAddresses(AF_INET, flags, NULL, list, &length);
    if (found == ERROR_BUFFER_OVERFLOW && length < 16777216) {
        free(list);
        list = malloc(length);
        if (!list) return;
        found = GetAdaptersAddresses(AF_INET, flags, NULL, list, &length);
    }
    if (found == NO_ERROR) {
        for (IP_ADAPTER_ADDRESSES* it = list; it; it = it->Next) {
            if (it->OperStatus != IfOperStatusUp || it->IfType == IF_TYPE_SOFTWARE_LOOPBACK) continue;
            for (IP_ADAPTER_UNICAST_ADDRESS* entry = it->FirstUnicastAddress; entry; entry = entry->Next) {
                if (!entry->Address.lpSockaddr || entry->Address.lpSockaddr->sa_family != AF_INET) continue;
                send_query(fd, bytes, count, ((struct sockaddr_in*)entry->Address.lpSockaddr)->sin_addr);
            }
        }
    }
    free(list);
#else
    struct ifaddrs* list = NULL;
    if (getifaddrs(&list) != 0) return;
    for (struct ifaddrs* it = list; it; it = it->ifa_next) {
        if (!it->ifa_addr || it->ifa_addr->sa_family != AF_INET || !(it->ifa_flags & IFF_UP)
            || !(it->ifa_flags & IFF_MULTICAST) || (it->ifa_flags & IFF_LOOPBACK)) continue;
        send_query(fd, bytes, count, ((struct sockaddr_in*)it->ifa_addr)->sin_addr);
    }
    freeifaddrs(list);
#endif
}

int br_phone_browse(const uint8_t* query, int length, int timeout_ms, br_phone_discovery_reply reply, void* context) {
    if (!initialize() || !query || length < 12 || !reply || timeout_ms < 1) return 0;
    Handle fd = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP);
    if (fd == BAD_SOCKET) return 0;
    struct sockaddr_in local = {0};
    local.sin_family = AF_INET;
    local.sin_addr.s_addr = htonl(INADDR_ANY);
    if (bind(fd, (struct sockaddr*)&local, sizeof(local)) != 0) { CLOSE_SOCKET(fd); return 0; }
    int ttl = 255;
    setsockopt(fd, IPPROTO_IP, IP_MULTICAST_TTL, (const char*)&ttl, sizeof(ttl));
    query_interfaces(fd, query, length);
    const uint64_t deadline = ticks() + (uint64_t)timeout_ms;
    for (int i = 0; i < 128; ++i) {
        uint64_t now = ticks();
        if (now >= deadline || ready(fd, 0, (int)(deadline - now)) <= 0) break;
        struct sockaddr_in peer = {0};
        AddressSize size = sizeof(peer);
        uint8_t packet[9000];
        int received = (int)recvfrom(fd, (char*)packet, sizeof(packet), 0, (struct sockaddr*)&peer, &size);
        char address[INET_ADDRSTRLEN];
        if (received >= 12 && ntohs(peer.sin_port) == 5353 &&
            inet_ntop(AF_INET, &peer.sin_addr, address, sizeof(address))) {
            reply(packet, received, address, context);
        }
    }
    CLOSE_SOCKET(fd);
    return 1;
}
