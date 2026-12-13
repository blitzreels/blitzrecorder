"use client";

import { useEffect, useRef, useState, type CSSProperties } from "react";
import { Captions, Maximize, Pause, Play, RotateCcw, Volume2, VolumeX } from "lucide-react";
import { assets, presentationFilm } from "@/lib/assets";
import { formatTime } from "@/lib/hosting/details";
import styles from "./tour.module.css";

type FilmVideo = HTMLVideoElement & { webkitEnterFullscreen?: () => void };

export function FilmPlayer() {
  const video = useRef<FilmVideo>(null);
  const [time, setTime] = useState(0);
  const [duration, setDuration] = useState(30);
  const [playing, setPlaying] = useState(false);
  const [volume, setVolume] = useState(1);
  const [captions, setCaptions] = useState(false);
  const [failed, setFailed] = useState(false);

  useEffect(() => {
    const film = video.current!;
    const syncCaptions = () => setCaptions(film.textTracks[0]?.mode === "showing");
    const syncControls = () => {
      film.controls = document.fullscreenElement === film;
    };
    film.textTracks.addEventListener("change", syncCaptions);
    film.addEventListener("fullscreenchange", syncControls);
    return () => {
      film.textTracks.removeEventListener("change", syncCaptions);
      film.removeEventListener("fullscreenchange", syncControls);
      film.pause();
    };
  }, []);

  function togglePlay() {
    const film = video.current!;
    if (film.controls) return;
    if (failed) film.load();
    if (film.paused) void film.play().catch(() => setPlaying(false));
    else film.pause();
  }

  function toggleMute() {
    const film = video.current!;
    if (film.volume === 0) film.volume = 1;
    film.muted = volume > 0;
  }

  function toggleCaptions() {
    const track = video.current!.textTracks[0];
    track.mode = track.mode === "showing" ? "disabled" : "showing";
  }

  async function fullscreen() {
    const film = video.current!;
    if (document.fullscreenEnabled) {
      try {
        await film.requestFullscreen();
        return;
      } catch {
        if (!film.webkitEnterFullscreen) return;
      }
    }
    film.webkitEnterFullscreen?.();
  }

  const ended = time >= duration;
  const Transport = playing ? Pause : ended || failed ? RotateCcw : Play;

  return (
    <div className={styles.film}>
      <video
        ref={video}
        src={presentationFilm}
        poster={assets.presentationPoster.src}
        aria-label="Record, edit, and export a video with BlitzRecorder"
        autoPlay
        playsInline
        onClick={togglePlay}
        onLoadedMetadata={({ currentTarget }) => setDuration(currentTarget.duration)}
        onTimeUpdate={({ currentTarget }) => setTime(currentTarget.currentTime)}
        onVolumeChange={({ currentTarget }) => setVolume(currentTarget.muted ? 0 : currentTarget.volume)}
        onPlay={() => setPlaying(true)}
        onPause={() => setPlaying(false)}
        onError={() => setFailed(true)}
        onLoadStart={() => setFailed(false)}
      >
        <track kind="captions" src="/videos/blitzrecorder-film.en.vtt" srcLang="en" label="English" />
      </video>
      <div className={styles.filmControls} role="group" aria-label="Film controls">
        <button
          type="button"
          onClick={togglePlay}
          autoFocus
          aria-label={failed ? "Retry film" : playing ? "Pause film" : ended ? "Replay film" : "Play film"}
        >
          <Transport size={18} fill={ended || failed ? "none" : "currentColor"} />
        </button>
        {failed ? (
          <span role="alert" className="flex-1">Film unavailable. Press retry to reload.</span>
        ) : (
          <>
            <span>{formatTime(time)}</span>
            <input
              type="range"
              aria-label="Seek film"
              aria-valuetext={`${formatTime(time)} of ${formatTime(duration)}`}
              min={0}
              max={duration}
              step={0.1}
              value={time}
              style={{ "--filled": `${(time / duration) * 100}%` } as CSSProperties}
              onChange={({ currentTarget }) => {
                video.current!.currentTime = currentTarget.valueAsNumber;
                setTime(currentTarget.valueAsNumber);
              }}
            />
            <span>{formatTime(duration)}</span>
            <button type="button" onClick={toggleMute} aria-label={volume ? "Mute film" : "Unmute film"}>
              {volume ? <Volume2 size={19} /> : <VolumeX size={19} />}
            </button>
            <input
              type="range"
              aria-label="Film volume"
              min={0}
              max={1}
              step={0.05}
              value={volume}
              style={{ "--filled": `${volume * 100}%` } as CSSProperties}
              onChange={({ currentTarget }) => {
                const film = video.current!;
                film.volume = currentTarget.valueAsNumber;
                film.muted = film.volume === 0;
                setVolume(film.volume);
              }}
            />
            <button type="button" onClick={toggleCaptions} aria-label="English captions" aria-pressed={captions}>
              <Captions size={20} />
            </button>
            {(document.fullscreenEnabled || "webkitEnterFullscreen" in HTMLVideoElement.prototype) && (
              <button type="button" onClick={fullscreen} aria-label="Fullscreen">
                <Maximize size={18} />
              </button>
            )}
          </>
        )}
      </div>
    </div>
  );
}
