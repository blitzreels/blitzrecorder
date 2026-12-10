"use client";

import { useEffect, useState } from "react";
import { Play, X } from "lucide-react";
import { Button } from "@/components/ui/button";
import { assets, presentationFilm } from "@/lib/assets";
import { trackJourneyEvent } from "@/lib/journey-events";

/** Opens the real BlitzRecorder launch film in a keyboard-accessible lightbox. */
export function FilmButton({ source = "hero" }: { source?: string }) {
  const [open, setOpen] = useState(false);

  useEffect(() => {
    if (!open) return;
    const onKeyDown = (event: KeyboardEvent) => {
      if (event.key === "Escape") setOpen(false);
    };
    window.addEventListener("keydown", onKeyDown);
    return () => window.removeEventListener("keydown", onKeyDown);
  }, [open]);

  function openFilm() {
    setOpen(true);
    trackJourneyEvent({
      eventName: "landing_film_opened",
      area: "landing",
      payload: { source },
    });
  }

  return (
    <>
      <Button
        variant="ghost"
        size="lg"
        onClick={openFilm}
        className="text-white/65 hover:bg-white/[0.05] hover:text-white"
      >
        <Play className="size-3.5 fill-current" />
        Watch film
      </Button>

      {open ? (
        <div
          role="dialog"
          aria-modal="true"
          aria-label="BlitzRecorder launch film"
          onClick={() => setOpen(false)}
          className="fixed inset-0 z-50 flex items-center justify-center bg-black/85 p-4 backdrop-blur-md sm:p-8"
        >
          <div
            onClick={(event) => event.stopPropagation()}
            className="relative w-full max-w-5xl overflow-hidden rounded-[20px] bg-black shadow-[0_0_0_1px_rgb(255_255_255/14%),0_40px_120px_rgb(0_0_0/95%)]"
          >
            <button
              type="button"
              onClick={() => setOpen(false)}
              aria-label="Close video"
              className="absolute top-3 right-3 z-10 grid size-9 place-items-center rounded-full bg-black/70 text-white/80 backdrop-blur transition-colors hover:bg-black hover:text-white"
            >
              <X className="size-4" />
            </button>
            <video
              src={presentationFilm}
              poster={assets.presentationPoster.src}
              controls
              autoPlay
              playsInline
              className="aspect-video w-full bg-black"
            />
          </div>
        </div>
      ) : null}
    </>
  );
}
