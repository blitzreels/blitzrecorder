"use client";

import { useEffect, useRef, useState } from "react";
import { Pause, Play } from "lucide-react";
import { JourneySectionView } from "@/components/site/journey-markers";
import { IPhone } from "@/components/site/devices";
import { realVideos } from "@/lib/assets";
import styles from "./studio.module.css";

const shorts = [
  { video: realVideos.shortTalk, name: "Camera", label: "A presenter speaking directly to the camera" },
  { video: realVideos.shortTutorial, name: "Tutorial", label: "A tutorial showing the screen above the presenter" },
  { video: realVideos.shortSplit, name: "Demo", label: "A product demo in split screen" },
];

export function MadeWith() {
  const [short, setShort] = useState(shorts[0]);
  const [playing, setPlaying] = useState(false);
  const player = useRef<HTMLVideoElement>(null);

  useEffect(() => {
    const video = player.current!;
    const observer = new IntersectionObserver(([entry]) => {
      if (!entry.isIntersecting) video.pause();
    });
    observer.observe(video);
    return () => observer.disconnect();
  }, [short]);

  return (
    <div id="made-with" className={styles.shorts}>
      <JourneySectionView area="landing" section="made_with" payload={{ page: "home" }} />
      <IPhone className="w-[min(218px,46vw)]">
        <video
          ref={player}
          key={short.name}
          src={short.video.src}
          poster={short.video.poster}
          muted
          loop
          playsInline
          onPause={() => setPlaying(false)}
          onPlay={() => setPlaying(true)}
          preload="none"
          aria-label={short.label}
          className="absolute inset-0 size-full object-cover"
        />
        <button
          type="button"
          aria-label={playing ? "Pause Short" : "Play Short"}
          className={styles.shortPlay}
          data-camera-only={short.video === realVideos.shortTalk}
          data-playing={playing}
          onClick={() => {
            const video = player.current;
            if (!video) return;
            if (video.paused) void video.play().catch(() => setPlaying(false));
            else video.pause();
          }}
        >
          {playing ? <Pause size={18} /> : <Play fill="currentColor" size={18} />}
        </button>
      </IPhone>
      <div role="group" aria-label="Shorts recorded with BlitzRecorder">
        {shorts.map((item) => (
          <button
            type="button"
            key={item.name}
            aria-pressed={short === item}
            onClick={() => {
              if (short === item) return;
              setPlaying(false);
              setShort(item);
            }}
          >
            {item.name}
          </button>
        ))}
      </div>
    </div>
  );
}
