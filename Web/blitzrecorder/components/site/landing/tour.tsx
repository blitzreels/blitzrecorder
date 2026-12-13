"use client";

import Image from "next/image";
import { useEffect, useRef, useState } from "react";
import { ArrowDown, MonitorPlay, MousePointerClick, Pause, Play, Scissors, Share2, Video } from "lucide-react";
import { phase } from "./use-scroll-progress";
import styles from "./tour.module.css";

const steps = [
  {
    start: 0,
    at: 0.15,
    title: "Start with a take.",
    label: "Record",
    icon: Video,
    text: "Capture your screen and camera on separate tracks.",
  },
  {
    start: 0.25,
    at: 0.36,
    title: "Pick your layout.",
    label: "Edit",
    icon: Scissors,
    text: "Open the take on your timeline and change the layout.",
  },
  {
    start: 0.44,
    at: 0.55,
    title: "Follow the click.",
    label: "Zoom",
    icon: MousePointerClick,
    text: "Follow a click with a smooth zoom. Keep the speaker in view.",
  },
  {
    start: 0.66,
    at: 0.74,
    title: "Save it in 4K.",
    label: "Export",
    icon: Share2,
    text: "Choose your resolution and quality, or share a link.",
  },
  {
    start: 0.84,
    at: 1,
    title: "Watch the result.",
    label: "Final clip",
    icon: MonitorPlay,
    text: "The finished take, exported directly from BlitzRecorder.",
  },
];
const still = "(prefers-reduced-motion: reduce), (max-height: 540px)";
const last = steps.length - 1;

function geometry({ section, stage }: { section: HTMLElement; stage: HTMLElement }) {
  const offset = section.getBoundingClientRect().top - parseFloat(getComputedStyle(stage).top);
  return { offset, distance: section.offsetHeight - stage.offsetHeight };
}

function draw({ panel, progress }: { panel: HTMLElement; progress: number }) {
  const ease = (range: [number, number]) => phase({ progress, start: range[0], end: range[1] });
  const record = ease([0, 0.12]) - ease([0.2, 0.32]);
  const finish = ease([0.8, 0.91]);
  const expand = record + finish;
  const detail = ease([0.45, 0.52]) - ease([0.58, 0.64]);
  const set = ({ name, value }: { name: string; value: number }) =>
    panel.style.setProperty("--" + name, String(value));

  set({ name: "expand", value: expand });
  set({ name: "chrome", value: 1 - Math.min(1, expand * 2) });
  set({ name: "recording", value: ease([0.08, 0.13]) - ease([0.19, 0.23]) });
  set({ name: "motion", value: ease([0.41, 0.47]) });
  set({ name: "export", value: ease([0.63, 0.69]) - ease([0.78, 0.83]) });
  set({ name: "detail", value: detail });
  set({ name: "entered", value: ease([0, 0.08]) });
}

export function Tour() {
  const section = useRef<HTMLElement>(null);
  const stage = useRef<HTMLDivElement>(null);
  const clip = useRef<HTMLVideoElement>(null);
  const [chapter, setChapter] = useState(0);
  const [intro, setIntro] = useState(true);
  const [playing, setPlaying] = useState(false);

  useEffect(() => {
    const container = section.current!;
    const panel = stage.current!;
    const video = clip.current!;
    const reduced = window.matchMedia(still);
    let frame = 0;
    let active: number | null = null;
    let staticMode = false;
    let target = 0;
    let displayed = -1;
    let previous = 0;
    let introVisible = true;

    function seek() {
      if (
        active === null ||
        active === last ||
        reduced.matches ||
        video.seeking ||
        video.readyState === 0 ||
        !video.paused
      )
        return;
      if (Math.abs(video.currentTime - target) > 0.035) video.currentTime = target;
    }

    function update(now: number) {
      frame = 0;
      if (reduced.matches) {
        if (!staticMode) {
          draw({ panel, progress: steps[0].at });
          setChapter(0);
          introVisible = false;
          setIntro(false);
          staticMode = true;
          active = null;
          displayed = -1;
        }
        return;
      }
      staticMode = false;
      const { offset, distance } = geometry({ section: container, stage: panel });
      const goal = Math.max(0, Math.min(1, -offset / distance));
      if (goal === 1 && offset < -distance - panel.offsetHeight) video.pause();
      if (goal === displayed) return;
      const delta = goal - displayed;
      const elapsed = Math.min(now - previous, 48);
      previous = now;
      if (displayed < 0 || Math.abs(delta) < 0.0005 || Math.abs(delta) > 0.32) displayed = goal;
      else {
        displayed += delta * (1 - Math.exp(-elapsed / 60));
        schedule();
      }
      const progress = displayed;
      const atStart = progress < 0.025;
      if (introVisible !== atStart) {
        introVisible = atStart;
        setIntro(introVisible);
      }
      const next = steps.findLastIndex((step) => progress >= step.start);
      if (next !== active) {
        video.pause();
        active = next;
        setChapter(next);
      }
      draw({ panel, progress });
      if (progress === 0 && video.preload === "none") return;
      if (progress > 0 && progress < 1 && video.preload === "none") video.preload = "auto";
      if (next === last) return;
      target =
        0.1 +
        0.49 * phase({ progress, start: 0.04, end: 0.37 }) +
        0.85 * phase({ progress, start: 0.42, end: 0.54 }) +
        2.98 * phase({ progress, start: 0.57, end: 0.69 });
      seek();
    }

    function schedule() {
      if (!frame) frame = requestAnimationFrame(update);
    }
    function onPreferenceChange() {
      video.pause();
      schedule();
    }

    video.addEventListener("loadeddata", seek);
    video.addEventListener("seeked", seek);
    reduced.addEventListener("change", onPreferenceChange);
    window.addEventListener("scroll", schedule, { passive: true });
    window.addEventListener("resize", schedule);
    schedule();
    return () => {
      cancelAnimationFrame(frame);
      video.removeEventListener("loadeddata", seek);
      video.removeEventListener("seeked", seek);
      reduced.removeEventListener("change", onPreferenceChange);
      window.removeEventListener("scroll", schedule);
      window.removeEventListener("resize", schedule);
    };
  }, []);

  function jump(step: (typeof steps)[number]) {
    const panel = stage.current!;
    const video = clip.current!;
    video.pause();
    if (window.matchMedia(still).matches) {
      draw({ panel, progress: step.at });
      setChapter(steps.indexOf(step));
      if (video.readyState) video.currentTime = 0;
      const bounds = panel.getBoundingClientRect();
      if (bounds.top < 78 || bounds.bottom > window.innerHeight) {
        panel.scrollIntoView({ block: "center", behavior: "instant" });
      }
      return;
    }
    const { offset, distance } = geometry({ section: section.current!, stage: panel });
    window.scrollTo({ top: window.scrollY + offset + step.at * distance, behavior: "smooth" });
  }

  function playClip() {
    const video = clip.current!;
    if (playing) video.pause();
    else {
      if (video.ended || video.currentTime >= video.duration - 0.25) video.currentTime = 0;
      void video.play().catch(() => setPlaying(false));
    }
  }

  return (
    <section ref={section} aria-label="Recording walkthrough" className={styles.sequence}>
      <div ref={stage} className={styles.stage}>
        <h2 className={styles.stepTitle}>{steps[chapter].title}</h2>
        <div className={styles.workspace}>
          <div className={styles.editor}>
            <Image
              src="/tour/editor.webp"
              alt="The Prism recording in BlitzRecorder with six zoom keyframes"
              fill
              preload
              unoptimized
            />
            <Image src="/tour/motion.webp" alt="" fill unoptimized loading="eager" className={styles.motion} />
          </div>
          <div className={styles.footage}>
            <video
              ref={clip}
              src="/tour/prism.mp4"
              poster="/tour/poster.webp"
              aria-label="The presenter clicks Tidal. The view zooms back out to show the blue gradient on the Mac."
              onPlay={() => setPlaying(true)}
              onPause={() => setPlaying(false)}
              preload="none"
              muted
              playsInline
            />
            {chapter === 2 && <Image src="/tour/zoom.webp" alt="" fill unoptimized className={styles.stillZoom} />}
            <Image src="/tour/recording.webp" alt="" width={610} height={94} unoptimized className={styles.hud} />
          </div>
          <div className={styles.export}>
            <Image src="/tour/export.webp" alt="" width={992} height={984} unoptimized />
          </div>
        </div>
        <div className={styles.rail} role="group" aria-label="Jump to a step">
          {steps.map((step) => (
            <button
              type="button"
              key={step.label}
              aria-pressed={steps[chapter] === step}
              onClick={() => jump(step)}
            >
              <step.icon aria-hidden="true" size={17} />
              {step.label}
            </button>
          ))}
        </div>
        <div className={styles.caption} aria-live="polite">
          {intro ? (
            <button type="button" onClick={() => jump(steps[0])}>
              <ArrowDown size={16} />
              Scroll through the recording
            </button>
          ) : (
            steps[chapter].text
          )}
        </div>
        {chapter === last && (
          <button
            type="button"
            className={styles.play}
            aria-label={playing ? "Pause clip" : "Play clip"}
            data-playing={playing}
            onClick={playClip}
          >
            {playing ? <Pause size={18} /> : <Play size={20} fill="currentColor" />}
          </button>
        )}
      </div>
    </section>
  );
}
