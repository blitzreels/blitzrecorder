"use client";

import type { ReactNode } from "react";
import { DownloadButton, GitHubStarButton } from "@/components/site/download-button";
import { NotifyForm } from "@/components/site/notify-form";
import { useRelease } from "@/components/site/release-context";
import { useUserOS } from "@/components/site/use-user-os";
import { Button } from "@/components/ui/button";
import { macCompatibility } from "@/lib/content";
import { WINDOWS_CI_WORKFLOW_URL } from "@/lib/release";
import { cn } from "@/lib/utils";

/**
 * The page's primary action cluster. Macs get a direct DMG download plus an open-source
 * GitHub star button; Windows visitors also see Windows Studio; phones/Linux get the
 * Mac link emailed so nobody downloads a DMG they can't open.
 */
export function GetApp({
  source,
  align,
  showStar = true,
  extra,
}: {
  source: string;
  align: "center" | "start";
  showStar?: boolean;
  extra?: ReactNode;
}) {
  const os = useUserOS();
  const release = useRelease();
  const elsewhere = os !== null && os !== "mac";
  const windowsHref = release?.windowsUrl ?? WINDOWS_CI_WORKFLOW_URL;

  return (
    <div className={cn("flex flex-col gap-4", align === "center" ? "items-center text-center" : "items-start")}>
      {elsewhere ? (
        <div className={cn("flex flex-col gap-3", align === "center" ? "items-center" : "items-start")}>
          <NotifyForm
            source={`download_link_${source}_${os}`}
            os={os}
            cta="Email me the Mac link"
            success="Sent. Open the email on your Mac."
          />
          <div className={cn("flex flex-wrap items-center gap-2.5", align === "center" ? "justify-center" : "justify-start")}>
            {os === "windows" ? (
              <Button variant="outline" size="default" render={<a href={windowsHref} target="_blank" rel="noopener" />}>
                {release?.windowsUrl ? "Download Windows Studio" : "Try Windows Studio build"}
              </Button>
            ) : null}
            {showStar ? <GitHubStarButton source={source} size="default" /> : null}
            {extra}
          </div>
        </div>
      ) : (
        <div className={cn("flex flex-wrap items-center gap-3", align === "center" ? "justify-center" : "justify-start")}>
          <DownloadButton
            source={source}
            size="lg"
            label="Download for Mac"
            className="px-6"
          />
          {showStar ? <GitHubStarButton source={source} size="lg" /> : null}
          {extra}
        </div>
      )}
      <p className="text-[13px] text-balance text-faint">
        {elsewhere ? "The Mac app has the full editor. " : ""}
        No account · No watermark · {macCompatibility}
      </p>
    </div>
  );
}
