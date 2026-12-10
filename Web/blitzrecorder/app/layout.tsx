import type { Metadata } from "next";
import { Geist, Geist_Mono } from "next/font/google";
import Script from "next/script";
import { readdir } from "node:fs/promises";
import path from "node:path";
import "./globals.css";
import { ReleaseProvider } from "@/components/site/release-context";
import { MarketingOnly } from "@/components/site/marketing-only";
import {
  getGitHubStars,
  getLatestRelease,
  FALLBACK_VERSION,
  RELEASES_URL,
  type Release,
} from "@/lib/release";
import { SITE_URL } from "@/lib/site";

/**
 * Self-hosted DMG fallback (server-only — uses fs, so it must not live in the
 * client-imported lib/release.ts). When the GitHub release lookup returns
 * nothing (rate limit, network blip, or no published DMG asset yet), serve the
 * newest DMG committed under public/downloads so the download CTA never 404s.
 */
async function resolveRelease(): Promise<Release | null> {
  const fromGitHub = await getLatestRelease();
  if (fromGitHub) return fromGitHub;
  try {
    const dir = path.join(process.cwd(), "public", "downloads");
    const [files, stars] = await Promise.all([readdir(dir), getGitHubStars()]);
    const dmgs = files.filter((name) => name.toLowerCase().endsWith(".dmg")).sort();
    const dmg = dmgs.at(-1);
    if (!dmg) return null;
    return {
      version: FALLBACK_VERSION,
      tag: `v${FALLBACK_VERSION}`,
      dmgUrl: `/downloads/${dmg}`,
      htmlUrl: RELEASES_URL,
      publishedAt: null,
      stars,
    };
  } catch {
    return null;
  }
}

const display = Geist({
  variable: "--font-display",
  subsets: ["latin"],
});

const sans = Geist({
  variable: "--font-sans",
  subsets: ["latin"],
});

const mono = Geist_Mono({
  variable: "--font-mono",
  subsets: ["latin"],
});

export const metadata: Metadata = {
  metadataBase: new URL(SITE_URL),
  title: {
    default: "BlitzRecorder: free, open-source screen recorder for Mac",
    template: "%s · BlitzRecorder",
  },
  description:
    "Native Swift screen and camera recorder for Mac. Multi-track timeline, silence removal, local transcripts, 4K 60fps export, iPhone camera, and a local MCP server. Free and open source.",
  openGraph: {
    title: "BlitzRecorder: free, open-source screen recorder for Mac",
    siteName: "BlitzRecorder",
    description:
      "Record your screen and camera, cut the pauses, and export in 4K 60fps. Native Swift, local-first, free and open source.",
    type: "website",
    url: SITE_URL,
  },
  twitter: {
    card: "summary_large_image",
  },
};

export default async function RootLayout({
  children,
}: Readonly<{
  children: React.ReactNode;
}>) {
  const release = await resolveRelease();
  return (
    <html
      lang="en"
      className={`dark ${display.variable} ${sans.variable} ${mono.variable}`}
    >
      <body>
        <MarketingOnly>
        <Script
          id="datafast-queue"
          strategy="afterInteractive"
          dangerouslySetInnerHTML={{
            __html: `
              window.datafast = window.datafast || function() {
                window.datafast.q = window.datafast.q || [];
                window.datafast.q.push(arguments);
              };
            `,
          }}
        />
        <Script
          defer
          data-website-id="dfid_BzjT2eJIF50AhugWpYPoM"
          data-domain="blitzrecorder.com"
          src="https://datafa.st/js/script.js"
          strategy="afterInteractive"
        />
        </MarketingOnly>
        <ReleaseProvider release={release}>{children}</ReleaseProvider>
      </body>
    </html>
  );
}
