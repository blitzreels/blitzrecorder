import { Check, Minus, X } from "lucide-react";
import { LandingSection } from "@/components/site/landing/landing-section";
import { cn } from "@/lib/utils";

type Cell =
  | { state: "yes"; text: string }
  | { state: "partial"; text: string }
  | { state: "no"; text: string };

type Row = {
  feature: string;
  blitz: Cell;
  cloud: Cell;
  paidMac: Cell;
};

const rows: Row[] = [
  {
    feature: "Price and license",
    blitz: { state: "yes", text: "Free · AGPL-3.0 open source" },
    cloud: { state: "no", text: "$15 to $29 / month" },
    paidMac: { state: "no", text: "$100 to $229+ license or renewal" },
  },
  {
    feature: "4K 60fps with no watermark",
    blitz: { state: "yes", text: "Included, no account" },
    cloud: { state: "partial", text: "Capped on free tiers" },
    paidMac: { state: "yes", text: "Paid license required" },
  },
  {
    feature: "16:9, 9:16, and 1:1 from one take",
    blitz: { state: "yes", text: "Separate raw tracks" },
    cloud: { state: "no", text: "Single flattened stream" },
    paidMac: { state: "partial", text: "Limited reframing" },
  },
  {
    feature: "One-click silence cutting",
    blitz: { state: "yes", text: "Built into the timeline" },
    cloud: { state: "partial", text: "Paid add-on tier" },
    paidMac: { state: "partial", text: "Manual or extra tool" },
  },
  {
    feature: "Local transcripts",
    blitz: { state: "yes", text: "Runs on your Mac, offline" },
    cloud: { state: "partial", text: "Requires cloud upload" },
    paidMac: { state: "no", text: "Usually not included" },
  },
  {
    feature: "Full-quality iPhone camera",
    blitz: { state: "yes", text: "Local Wi-Fi, full resolution" },
    cloud: { state: "no", text: "Webcam or compressed feed" },
    paidMac: { state: "partial", text: "Compressed Continuity stream" },
  },
  {
    feature: "Local MCP server for agents",
    blitz: { state: "yes", text: "Built-in loopback endpoint" },
    cloud: { state: "no", text: "Not available" },
    paidMac: { state: "no", text: "Not available" },
  },
  {
    feature: "Files and privacy",
    blitz: { state: "yes", text: "Local folders, no telemetry" },
    cloud: { state: "no", text: "Cloud-hosted by default" },
    paidMac: { state: "partial", text: "Closed binary and license checks" },
  },
];

export function Comparison() {
  return (
    <LandingSection
      id="compare"
      section="comparison"
      title="How it compares."
      intro="What you get for free in BlitzRecorder versus paid cloud tools and closed-source Mac recorders."
      action={null}
    >
      <div className="studio-panel overflow-x-auto rounded-[20px]">
        <table className="w-full min-w-[680px] border-collapse text-left">
          <thead>
            <tr className="border-b border-white/[0.08]">
              <th className="px-5 py-5 text-[13px] font-medium text-white/45 sm:px-6">Capability</th>
              <th className="bg-white/[0.03] px-5 py-5 sm:px-6">
                <span className="block text-[15px] font-semibold text-white">BlitzRecorder</span>
                <span className="mt-0.5 block text-[12px] text-white/50">Free · Open source</span>
              </th>
              <th className="px-5 py-5 sm:px-6">
                <span className="block text-[14px] font-medium text-white/65">Cloud recorders</span>
                <span className="mt-0.5 block text-[12px] text-white/35">SaaS subscriptions</span>
              </th>
              <th className="px-5 py-5 sm:px-6">
                <span className="block text-[14px] font-medium text-white/65">Paid Mac recorders</span>
                <span className="mt-0.5 block text-[12px] text-white/35">Closed-source licenses</span>
              </th>
            </tr>
          </thead>
          <tbody className="divide-y divide-white/[0.06]">
            {rows.map((row) => (
              <tr key={row.feature}>
                <th scope="row" className="px-5 py-4 text-[14px] font-medium text-white/80 sm:px-6">
                  {row.feature}
                </th>
                <td className="bg-white/[0.03] px-5 py-4 sm:px-6">
                  <CellBadge cell={row.blitz} highlight />
                </td>
                <td className="px-5 py-4 sm:px-6">
                  <CellBadge cell={row.cloud} highlight={false} />
                </td>
                <td className="px-5 py-4 sm:px-6">
                  <CellBadge cell={row.paidMac} highlight={false} />
                </td>
              </tr>
            ))}
          </tbody>
        </table>
      </div>
    </LandingSection>
  );
}

function CellBadge({ cell, highlight }: { cell: Cell; highlight: boolean }) {
  return (
    <span className="inline-flex items-center gap-2 text-[13px] leading-5">
      {cell.state === "yes" ? (
        <Check
          className={cn("size-4 shrink-0", highlight ? "text-primary" : "text-white/45")}
          strokeWidth={2.3}
        />
      ) : cell.state === "partial" ? (
        <Minus className="size-4 shrink-0 text-white/35" strokeWidth={2.2} />
      ) : (
        <X className="size-4 shrink-0 text-white/25" strokeWidth={2.2} />
      )}
      <span className={cn(highlight ? "font-medium text-white" : "text-white/50")}>{cell.text}</span>
    </span>
  );
}
