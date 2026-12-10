"use client";

import Image from "next/image";
import { useState } from "react";
import { Check, Copy } from "lucide-react";
import { LandingSection } from "@/components/site/landing/landing-section";
import { assets } from "@/lib/assets";
import { RELEASES_URL } from "@/lib/release";
import { trackJourneyEvent } from "@/lib/journey-events";
import { cn } from "@/lib/utils";

type AgentClient = "claude" | "codex" | "curl";

const agentSnippets: Record<AgentClient, { label: string; command: string }> = {
  claude: {
    label: "Claude Code",
    command: "claude mcp add --transport http blitzrecorder http://127.0.0.1:18473/mcp",
  },
  codex: {
    label: "Codex",
    command: "codex mcp add blitzrecorder --url http://127.0.0.1:18473/mcp",
  },
  curl: {
    label: "HTTP",
    command:
      'curl -s http://127.0.0.1:18473/mcp -H "Content-Type: application/json" -d \'{"jsonrpc":"2.0","id":1,"method":"tools/list"}\'',
  },
};

const mcpTools = [
  { name: "projects_list", desc: "List takes by date or transcript" },
  { name: "project_get", desc: "Read source files and export settings" },
  { name: "project_transcript", desc: "Return the local transcript" },
  { name: "projects_export_as_is", desc: "Queue MP4 exports with saved edits" },
  { name: "export_status", desc: "Check job progress and output path" },
];

const transcriptLines = [
  {
    time: "00:04",
    speaker: "Virgile",
    text: "Hit record once. Screen, camera, mic, and Mac audio stay on separate tracks.",
  },
  {
    time: "00:12",
    speaker: "Virgile",
    text: "Cut the pauses in one click and export 4K 60fps from your Mac.",
  },
  {
    time: "00:19",
    speaker: "Virgile",
    text: "Your recordings stay on disk unless you decide to share a link.",
  },
];

export function FeaturesBento() {
  const [client, setClient] = useState<AgentClient>("claude");
  const [copied, setCopied] = useState(false);

  async function copyCommand() {
    try {
      await navigator.clipboard.writeText(agentSnippets[client].command);
      setCopied(true);
      trackJourneyEvent({
        eventName: "mcp_command_copied",
        area: "landing",
        payload: { client },
      });
      window.setTimeout(() => setCopied(false), 1800);
    } catch {
      // Clipboard may be unavailable in restricted contexts.
    }
  }

  return (
    <LandingSection
      id="features"
      section="features"
      title="Everything included in the Mac app."
      intro="A native Swift recorder with a multi-track editor, local transcription, and an MCP server for local coding agents."
      action={null}
    >
      <div className="grid gap-5 lg:grid-cols-12">
        {/* Multi-track editor */}
        <article className="studio-panel flex flex-col justify-between overflow-hidden rounded-[20px] p-6 sm:p-8 lg:col-span-7">
          <div>
            <h3 className="text-xl font-semibold tracking-[-0.02em] sm:text-[22px]">
              Edit on a real timeline.
            </h3>
            <p className="mt-2.5 max-w-[52ch] text-[15px] leading-6 text-muted-foreground">
              Add zooms, switch scenes mid-take, place text overlays, blur sensitive areas, and export up to 4K 60fps
              at up to 2x speed.
            </p>
          </div>

          <div className="relative mt-7 overflow-hidden rounded-[10px] border border-white/[0.08] bg-black">
            <Image
              src={assets.editor}
              alt="BlitzRecorder multi-track editor showing a vertical split layout with screen, camera, mic, and Mac audio tracks"
              className="h-auto w-full object-cover"
              sizes="(min-width: 1024px) 620px, 100vw"
            />
          </div>
        </article>

        {/* Local transcripts */}
        <article className="studio-panel flex flex-col justify-between rounded-[20px] p-6 sm:p-8 lg:col-span-5">
          <div>
            <h3 className="text-xl font-semibold tracking-[-0.02em] sm:text-[22px]">
              Transcripts and speakers, made on your Mac.
            </h3>
            <p className="mt-2.5 text-[15px] leading-6 text-muted-foreground">
              Download the speech models once and transcribe locally. Copy transcripts from Projects and keep private
              takes on your machine.
            </p>
          </div>

          <div className="mt-7 rounded-[12px] border border-white/[0.08] bg-[#09090b] p-4 sm:p-5">
            <div className="mb-3.5 flex items-center justify-between border-b border-white/[0.07] pb-2.5 font-mono text-[11px] text-white/40">
              <span>transcript.json</span>
              <span>Local model · 0 KB uploaded</span>
            </div>
            <ol className="flex flex-col gap-3.5">
              {transcriptLines.map((line) => (
                <li key={line.time} className="grid grid-cols-[44px_minmax(0,1fr)] gap-3 text-[13px] leading-5">
                  <span className="font-mono text-[11px] text-white/40 tabular-nums">{line.time}</span>
                  <div>
                    <span className="mr-2 font-medium text-white">{line.speaker}</span>
                    <span className="text-white/65">{line.text}</span>
                  </div>
                </li>
              ))}
            </ol>
          </div>
        </article>

        {/* Local MCP server */}
        <article className="studio-panel flex flex-col justify-between rounded-[20px] p-6 sm:p-8 lg:col-span-7">
          <div>
            <h3 className="text-xl font-semibold tracking-[-0.02em] sm:text-[22px]">
              Local MCP server for AI agents.
            </h3>
            <p className="mt-2.5 max-w-[54ch] text-[15px] leading-6 text-muted-foreground">
              While BlitzRecorder is open, it listens on loopback only (
              <code className="font-mono text-[13px] text-white/80">127.0.0.1:18473/mcp</code>). Connect Claude Code
              or Codex to find recordings, read transcripts, and queue exports.
            </p>
          </div>

          <div className="mt-6 overflow-hidden rounded-[12px] border border-white/[0.08] bg-[#09090b]">
            <div className="flex flex-wrap items-center justify-between gap-2 border-b border-white/[0.07] px-3 py-2">
              <div className="flex items-center gap-1" role="tablist" aria-label="MCP client setup">
                {(Object.keys(agentSnippets) as AgentClient[]).map((key) => (
                  <button
                    key={key}
                    type="button"
                    role="tab"
                    aria-selected={client === key}
                    onClick={() => setClient(key)}
                    className={cn(
                      "rounded-md px-2.5 py-1 text-[12px] transition-colors",
                      client === key ? "bg-white/10 font-medium text-white" : "text-white/45 hover:text-white/80",
                    )}
                  >
                    {agentSnippets[key].label}
                  </button>
                ))}
              </div>
              <button
                type="button"
                onClick={copyCommand}
                className="inline-flex items-center gap-1.5 rounded-md px-2.5 py-1 text-[12px] text-white/60 transition-colors hover:bg-white/[0.07] hover:text-white"
              >
                {copied ? <Check className="size-3.5 text-primary" /> : <Copy className="size-3.5" />}
                {copied ? "Copied" : "Copy"}
              </button>
            </div>
            <pre className="overflow-x-auto px-4 py-3.5 font-mono text-[12px] leading-6 text-white/90">
              <code>{agentSnippets[client].command}</code>
            </pre>
          </div>

          <dl className="mt-5 grid gap-x-6 gap-y-2.5 border-t border-white/[0.07] pt-5 sm:grid-cols-2">
            {mcpTools.map((tool) => (
              <div key={tool.name} className="flex flex-col">
                <dt className="font-mono text-[12px] text-white/85">{tool.name}</dt>
                <dd className="text-[12px] leading-5 text-white/45">{tool.desc}</dd>
              </div>
            ))}
          </dl>
        </article>

        {/* Native Swift architecture */}
        <article className="studio-panel flex flex-col justify-between rounded-[20px] p-6 sm:p-8 lg:col-span-5">
          <div>
            <h3 className="text-xl font-semibold tracking-[-0.02em] sm:text-[22px]">
              Native Swift and Metal.
            </h3>
            <p className="mt-2.5 text-[15px] leading-6 text-muted-foreground">
              Built directly on ScreenCaptureKit and AVFoundation, with hardware-accelerated capture and export and
              automatic updates through Sparkle.
            </p>
          </div>

          <dl className="mt-7 divide-y divide-white/[0.07] border-y border-white/[0.07]">
            <SpecRow label="Mac app" value="macOS 15+, Apple silicon and Intel" />
            <SpecRow label="iPhone camera" value="iOS 18+ local network companion" />
            <SpecRow label="Telemetry" value="None (no analytics or crash SDK)" />
            <SpecRow label="License" value="AGPL-3.0-only" />
          </dl>

          <p className="mt-5 text-[13px] leading-5 text-white/55">
            On Windows? An early Windows Studio capture app is on{" "}
            <a href={RELEASES_URL} target="_blank" rel="noopener" className="text-white underline decoration-white/30 underline-offset-4 hover:decoration-white">
              GitHub Releases
            </a>
            .
          </p>
        </article>
      </div>
    </LandingSection>
  );
}

function SpecRow({ label, value }: { label: string; value: string }) {
  return (
    <div className="flex items-baseline justify-between gap-4 py-3 text-[13px]">
      <dt className="text-white/45">{label}</dt>
      <dd className="text-right font-medium text-white/90">{value}</dd>
    </div>
  );
}
