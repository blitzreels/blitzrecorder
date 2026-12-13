"use client";

import { useState } from "react";
import { Check, Copy, Captions, Cpu, Layers, LockKeyhole, MousePointer2, Plus, Terminal } from "lucide-react";
import { LandingSection } from "@/components/site/landing/landing-section";
import styles from "./studio.module.css";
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

const tools = [
  {
    icon: Layers,
    name: "Separate source files",
    description: "Go back to the original screen, camera, microphone, and Mac audio whenever you need a new cut.",
  },
  {
    icon: MousePointer2,
    name: "Cursor tracking",
    description: "Smooth out shaky movements, highlight clicks, and fine-tune the zoom with keyframes.",
  },
  {
    icon: Captions,
    name: "Offline transcripts",
    description: "Download the speech model once. Transcribe takes and identify speakers on your Mac.",
  },
  {
    icon: LockKeyhole,
    name: "Privacy tools",
    description: "Blur sensitive areas before you share. Your recordings stay on disk until you choose to upload.",
  },
  {
    icon: Cpu,
    name: "Native Mac performance",
    description:
      "Swift and Metal handle capture and export on Apple silicon and Intel Macs running macOS 15 or later.",
  },
  {
    icon: Terminal,
    name: "Local MCP server",
    description: "Let Claude Code or Codex find recordings, read transcripts, and queue exports from your Mac.",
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
      title="Made for your Mac."
      intro="Capture, edit, and transcribe locally. No account required, no recording limit, and no telemetry."
      action={null}
    >
      <div className={styles.tools}>
        {tools.map((tool) => (
          <article key={tool.name}>
            <tool.icon size={25} strokeWidth={1.6} />
            <h3>{tool.name}</h3>
            <p>{tool.description}</p>
          </article>
        ))}
      </div>
      <details className={styles.details}>
        <summary>
          Connect an AI agent to BlitzRecorder
          <Plus size={20} />
        </summary>
        <p className="mt-1 text-[15px] leading-6 text-white/70">
          Open BlitzRecorder, then connect to its local MCP server on this Mac.
        </p>
        <div className="mt-6 overflow-hidden rounded-[12px] border border-white/[0.08] bg-[#09090b]">
          <div className="flex flex-wrap items-center justify-between gap-2 border-b border-white/[0.07] px-3 py-2">
            <div className="flex items-center gap-1" role="group" aria-label="MCP client setup">
              {(Object.keys(agentSnippets) as AgentClient[]).map((key) => (
                <button
                  key={key}
                  type="button"
                  aria-pressed={client === key}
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
        <a
          href={RELEASES_URL}
          target="_blank"
          rel="noopener"
          className="mt-4 inline-block text-sm underline underline-offset-4"
        >
          GitHub Releases
        </a>
      </details>
    </LandingSection>
  );
}
