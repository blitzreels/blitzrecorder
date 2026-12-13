"use client";

import { useEffect, useRef, useState, type ReactNode } from "react";
import { ChevronDown, Monitor } from "lucide-react";
import { DownloadButton, GitHubStarButton } from "@/components/site/download-button";
import { NotifyForm } from "@/components/site/notify-form";
import { useRelease } from "@/components/site/release-context";
import { useUserOS } from "@/components/site/use-user-os";
import { macCompatibility } from "@/lib/content";
import { cn } from "@/lib/utils";
import styles from "./tour.module.css";

function Platforms() {
  const release = useRelease();
  return (
    <ul className={styles.platforms}>
      <li>
        <Monitor size={16} />
        Windows
        {release?.windowsUrl ? <a href={release.windowsUrl}>Download</a> : <span>Coming soon</span>}
      </li>
      <li>
        <Monitor size={16} />
        Linux
        {release?.linuxUrl ? (
          <a href={release.linuxUrl} aria-label="Download Linux beta for Ubuntu 24.04 x86-64">
            Beta · .deb
          </a>
        ) : <span>Coming soon</span>}
      </li>
    </ul>
  );
}

function PrimaryDownload({ source }: { source: string }) {
  const [expanded, setExpanded] = useState(false);
  const control = useRef<HTMLDivElement>(null);
  const trigger = useRef<HTMLButtonElement>(null);
  useEffect(() => {
    if (!expanded) return;
    function closeOutside(event: Event) {
      if (!control.current?.contains(event.target as Node)) setExpanded(false);
    }
    function onKey(event: KeyboardEvent) {
      if (event.key !== "Escape") return;
      setExpanded(false);
      trigger.current?.focus();
    }
    document.addEventListener("pointerdown", closeOutside);
    document.addEventListener("focusin", closeOutside);
    document.addEventListener("keydown", onKey);
    return () => {
      document.removeEventListener("pointerdown", closeOutside);
      document.removeEventListener("focusin", closeOutside);
      document.removeEventListener("keydown", onKey);
    };
  }, [expanded]);

  return (
    <div className={styles.download} ref={control}>
      <DownloadButton source={source} size="lg" label="Download for Mac" className={styles.primary} />
      <button
        ref={trigger}
        aria-label="Other platforms"
        type="button"
        aria-expanded={expanded}
        aria-controls="platforms"
        onClick={() => setExpanded(!expanded)}
      >
        <ChevronDown size={16} />
      </button>
      <div hidden={!expanded} id="platforms" className={styles.options}>
        <p>{macCompatibility}</p>
        <Platforms />
      </div>
    </div>
  );
}

export function GetApp({ source, align, extra }: { source: string; align: "center" | "start"; extra?: ReactNode }) {
  const os = useUserOS();
  if (extra) {
    return (
      <div className={styles.actions}>
        <PrimaryDownload source={source} />
        {extra}
      </div>
    );
  }
  return (
    <div className={cn("flex flex-col gap-5", align === "center" ? "items-center text-center" : "items-start")}>
      <div className={cn("flex flex-wrap items-center gap-3", align === "center" && "justify-center")}>
        <DownloadButton source={source} size="lg" label="Download for Mac" className="px-5" />
        <GitHubStarButton source={source} size="lg" />
      </div>
      <p className="text-[13px] text-balance text-white/65">{macCompatibility}</p>
      <Platforms />
      {os && os !== "mac" && (
        <NotifyForm
          source={`download_link_${source}_${os}`}
          os={os}
          cta="Email me the Mac link"
          success="Sent. Open the email on your Mac."
        />
      )}
    </div>
  );
}
