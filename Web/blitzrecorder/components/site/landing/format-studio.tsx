"use client";

import Image from "next/image";
import { useState } from "react";
import {
  ArrowLeftRight,
  Camera,
  Maximize,
  PictureInPicture2,
  RectangleHorizontal,
  RectangleVertical,
  Square,
} from "lucide-react";
import { JourneySectionView } from "@/components/site/journey-markers";
import { Section } from "@/components/ui/layout";
import { trackJourneyEvent } from "@/lib/journey-events";
import styles from "./studio.module.css";

const layouts = [
  { id: "split-16x9", icon: RectangleHorizontal, name: "Side by side", ratio: "16:9" },
  { id: "shorts-9x16", icon: RectangleVertical, name: "Shorts", ratio: "9:16" },
  { id: "pip-16x9", icon: PictureInPicture2, name: "Picture in picture", ratio: "16:9" },
  { id: "square-1x1", icon: Square, name: "Square", ratio: "1:1" },
  { id: "camera-16x9", icon: Camera, name: "Camera only", ratio: "16:9" },
];

export function FormatStudio() {
  const [layout, setLayout] = useState(layouts[0]);
  const [padded, setPadded] = useState(true);
  const [swapped, setSwapped] = useState(false);

  function choose(item: (typeof layouts)[number]) {
    setLayout(item);
    trackJourneyEvent({
      eventName: "landing_demo_changed",
      area: "landing",
      payload: { demo: "format_studio", control: "layout", value: item.id },
    });
  }

  return (
    <Section id="formats" width="page" className={styles.formats}>
      <JourneySectionView area="landing" section="format_studio" payload={{ page: "home" }} />
      <div className={styles.intro}>
        <h2>
          One take. <br />
          Five ways to frame it.
        </h2>
        <p>
          BlitzRecorder saves your screen and camera separately. Switch from a widescreen tutorial to a vertical
          Short after recording.
        </p>
      </div>
      <div className={styles.layouts} role="group" aria-label="Video layout formats">
        {layouts.map((item) => (
          <button key={item.id} type="button" onClick={() => choose(item)} aria-pressed={layout === item}>
            <item.icon size={19} />
            <span>{item.name}</span>
            <small>{item.ratio}</small>
          </button>
        ))}
      </div>
      <div className={styles.preview}>
        <div className={styles.canvas}>
          <div className={styles.frame} data-mode={layout.id} data-swapped={swapped} data-padded={padded}>
            <div className={styles.screen}>
              <Image src="/tour/desktop.webp" alt="A Mac desktop with the Afterglow preset open in Prism" fill unoptimized />
            </div>
            <div className={styles.camera}>
              <Image src="/tour/camera.webp" alt="The speaker on camera" fill unoptimized />
            </div>
          </div>
        </div>
        <div className={styles.adjust}>
          <button type="button" onClick={() => setPadded(!padded)} aria-pressed={padded}>
            <Maximize size={15} /> Padding
          </button>
          <button
            type="button"
            disabled={layout.id === "camera-16x9"}
            onClick={() => setSwapped(!swapped)}
            aria-pressed={swapped}
          >
            <ArrowLeftRight size={16} /> Swap sides
          </button>
        </div>
      </div>
    </Section>
  );
}
