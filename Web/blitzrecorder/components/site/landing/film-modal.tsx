"use client";

import { useRef, useState } from "react";
import { Play, X } from "lucide-react";
import { trackJourneyEvent } from "@/lib/journey-events";
import { FilmPlayer } from "./film-player";
import styles from "./tour.module.css";

export function FilmButton({ source }: { source: string }) {
  const dialog = useRef<HTMLDialogElement>(null);
  const [open, setOpen] = useState(false);

  function openFilm() {
    dialog.current?.showModal();
    setOpen(true);
    trackJourneyEvent({ eventName: "landing_film_opened", area: "landing", payload: { source } });
  }

  return (
    <>
      <button type="button" onClick={openFilm} className={styles.watch} aria-haspopup="dialog">
        <Play size={15} fill="currentColor" />
        Watch film <span>0:30</span>
      </button>
      <dialog
        ref={dialog}
        aria-label="BlitzRecorder launch film"
        onClose={() => setOpen(false)}
        onClick={(event) => {
          if (event.target === dialog.current) dialog.current.close();
        }}
        className={styles.dialog}
      >
        <button type="button" className={styles.closeFilm} onClick={() => dialog.current?.close()} aria-label="Close video">
          <X size={20} />
        </button>
        {open && <FilmPlayer />}
      </dialog>
    </>
  );
}
