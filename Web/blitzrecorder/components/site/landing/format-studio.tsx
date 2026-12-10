"use client";

import Image from "next/image";
import { useState } from "react";
import { ArrowLeftRight } from "lucide-react";
import { LandingSection } from "@/components/site/landing/landing-section";
import { assets } from "@/lib/assets";
import { trackJourneyEvent } from "@/lib/journey-events";
import { cn } from "@/lib/utils";

type LayoutMode = "split-16x9" | "shorts-9x16" | "pip-16x9" | "square-1x1" | "camera-16x9";

const formats: { id: LayoutMode; label: string; spec: string }[] = [
  { id: "split-16x9", label: "16:9 Split", spec: "3840 × 2160 · 60 fps" },
  { id: "shorts-9x16", label: "9:16 Shorts", spec: "1080 × 1920 · 60 fps" },
  { id: "pip-16x9", label: "Picture-in-Picture", spec: "3840 × 2160 · 60 fps" },
  { id: "square-1x1", label: "1:1 Square", spec: "2160 × 2160 · 60 fps" },
  { id: "camera-16x9", label: "Camera", spec: "3840 × 2160 · 60 fps" },
];

const sourceFiles = [
  { name: "screen.mov", color: "bg-track-screen" },
  { name: "camera.mov", color: "bg-track-camera" },
  { name: "audio.m4a", color: "bg-track-mic" },
  { name: "system-audio.m4a", color: "bg-track-system" },
];

/**
 * Interactive demonstration of BlitzRecorder's core architecture:
 * screen, camera, mic, and system audio are saved separately, so one take exports cleanly to any ratio.
 */
export function FormatStudio() {
  const [mode, setMode] = useState<LayoutMode>("split-16x9");
  const [padding, setPadding] = useState(true);
  const [swapped, setSwapped] = useState(false);

  const active = formats.find((item) => item.id === mode) ?? formats[0];
  const canSwap = mode !== "camera-16x9";

  function selectMode(next: LayoutMode) {
    setMode(next);
    trackJourneyEvent({
      eventName: "landing_demo_changed",
      area: "landing",
      payload: { demo: "format_studio", control: "layout", value: next },
    });
  }

  return (
    <LandingSection
      id="formats"
      section="format_studio"
      title="Record once. Export in every format."
      intro="Screen, camera, mic, and Mac audio are saved as separate files on your Mac. Reframe the same take for YouTube, Shorts, or X after you finish."
      action={null}
    >
      <div className="product-surface overflow-hidden rounded-[18px] bg-[#0e0e10]">
        <div className="flex flex-wrap items-center justify-between gap-3 border-b border-white/[0.07] px-4 py-3 sm:px-5">
          <div className="flex flex-wrap items-center gap-1" role="tablist" aria-label="Video layout formats">
            {formats.map(({ id, label }) => {
              const selected = id === mode;
              return (
                <button
                  key={id}
                  type="button"
                  role="tab"
                  aria-selected={selected}
                  onClick={() => selectMode(id)}
                  className={cn(
                    "rounded-full px-3.5 py-1.5 text-[13px] font-medium transition-colors",
                    selected
                      ? "bg-white text-black"
                      : "text-white/60 hover:bg-white/[0.06] hover:text-white",
                  )}
                >
                  {label}
                </button>
              );
            })}
          </div>

          <div className="flex items-center gap-1.5">
            <button
              type="button"
              onClick={() => setPadding((v) => !v)}
              aria-pressed={padding}
              className={cn(
                "rounded-full px-3 py-1.5 text-[12px] font-medium transition-colors",
                padding ? "bg-white/[0.1] text-white" : "text-white/50 hover:text-white",
              )}
            >
              Padding
            </button>
            {canSwap ? (
              <button
                type="button"
                onClick={() => setSwapped((v) => !v)}
                aria-pressed={swapped}
                className="inline-flex items-center gap-1.5 rounded-full px-3 py-1.5 text-[12px] font-medium text-white/60 transition-colors hover:bg-white/[0.06] hover:text-white"
              >
                <ArrowLeftRight className="size-3.5" />
                Swap
              </button>
            ) : null}
          </div>
        </div>

        <div className="flex min-h-[360px] items-center justify-center bg-[#09090b] px-4 py-8 sm:min-h-[460px] sm:px-8 sm:py-10">
          <div
            className={cn(
              "relative overflow-hidden shadow-[0_30px_80px_-24px_rgb(0_0_0/95%),0_0_0_1px_rgb(255_255_255/10%)] transition-all duration-500 ease-out-expo",
              mode === "shorts-9x16"
                ? "aspect-[9/16] w-[240px] sm:w-[266px]"
                : mode === "square-1x1"
                  ? "aspect-square w-[310px] sm:w-[390px]"
                  : "aspect-video w-full max-w-[740px]",
              padding ? "rounded-[14px] bg-[#141518] p-3 sm:p-4" : "rounded-[8px] bg-black p-0",
            )}
          >
            {mode === "split-16x9" ? (
              <div className={cn("grid h-full w-full grid-cols-[1fr_1.65fr] gap-2.5", swapped && "grid-cols-[1.65fr_1fr]")}>
                <MediaTile
                  src={swapped ? assets.screenTake : assets.cameraTake}
                  alt={swapped ? "Code editor screen capture" : "Presenter on camera"}
                  rounded={padding}
                  objectPosition={swapped ? "left center" : "center 20%"}
                />
                <MediaTile
                  src={swapped ? assets.cameraTake : assets.screenTake}
                  alt={swapped ? "Presenter on camera" : "Code editor screen capture"}
                  rounded={padding}
                  objectPosition={swapped ? "center 20%" : "left center"}
                />
              </div>
            ) : null}

            {mode === "shorts-9x16" ? (
              <div className="grid h-full w-full grid-rows-2 gap-2">
                <MediaTile
                  src={swapped ? assets.cameraTake : assets.screenTake}
                  alt={swapped ? "Presenter on camera" : "Code editor screen capture"}
                  rounded={padding}
                  objectPosition={swapped ? "center 20%" : "center center"}
                />
                <MediaTile
                  src={swapped ? assets.screenTake : assets.cameraTake}
                  alt={swapped ? "Code editor screen capture" : "Presenter on camera"}
                  rounded={padding}
                  objectPosition={swapped ? "center center" : "center 18%"}
                />
              </div>
            ) : null}

            {mode === "pip-16x9" ? (
              <div className="relative h-full w-full">
                <MediaTile
                  src={assets.screenTake}
                  alt="Full-screen code editor recording"
                  rounded={padding}
                  objectPosition="left top"
                />
                <div
                  className={cn(
                    "absolute bottom-3 aspect-[4/3] w-[30%] overflow-hidden rounded-[10px] shadow-[0_14px_34px_rgb(0_0_0/75%),0_0_0_1px_rgb(255_255_255/20%)] transition-all duration-300",
                    swapped ? "left-3" : "right-3",
                  )}
                >
                  <Image
                    src={assets.cameraTake}
                    alt="Floating picture-in-picture presenter"
                    fill
                    sizes="240px"
                    className="object-cover object-[center_20%]"
                  />
                </div>
              </div>
            ) : null}

            {mode === "square-1x1" ? (
              <div className="grid h-full w-full grid-rows-[1.15fr_1fr] gap-2">
                <MediaTile
                  src={swapped ? assets.cameraTake : assets.screenTake}
                  alt={swapped ? "Presenter on camera" : "Code editor screen capture"}
                  rounded={padding}
                  objectPosition={swapped ? "center 20%" : "left center"}
                />
                <MediaTile
                  src={swapped ? assets.screenTake : assets.cameraTake}
                  alt={swapped ? "Code editor screen capture" : "Presenter on camera"}
                  rounded={padding}
                  objectPosition={swapped ? "left center" : "center 18%"}
                />
              </div>
            ) : null}

            {mode === "camera-16x9" ? (
              <MediaTile
                src={assets.cameraTake}
                alt="Full-frame talking head camera shot"
                rounded={padding}
                objectPosition="center 20%"
              />
            ) : null}
          </div>
        </div>

        <div className="flex flex-wrap items-center justify-between gap-3 border-t border-white/[0.07] px-4 py-3.5 font-mono text-[12px] text-white/45 sm:px-5">
          <span className="tabular-nums">{active.spec}</span>
          <div className="flex flex-wrap items-center gap-x-4 gap-y-1.5">
            {sourceFiles.map(({ name, color }) => (
              <span key={name} className="inline-flex items-center gap-1.5 text-white/60">
                <span className={cn("size-1.5 rounded-full", color)} />
                {name}
              </span>
            ))}
          </div>
        </div>
      </div>
    </LandingSection>
  );
}

function MediaTile({
  src,
  alt,
  rounded,
  objectPosition,
}: {
  src: typeof assets.screenTake;
  alt: string;
  rounded: boolean;
  objectPosition: string;
}) {
  return (
    <div
      className={cn(
        "relative h-full w-full overflow-hidden bg-black",
        rounded ? "rounded-[8px]" : "rounded-none",
      )}
    >
      <Image
        src={src}
        alt={alt}
        fill
        sizes="(min-width: 1024px) 520px, 90vw"
        className="object-cover"
        style={{ objectPosition }}
      />
    </div>
  );
}
