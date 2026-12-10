import { Check } from "@/components/site/icons";
import { GetApp } from "@/components/site/landing/get-app";
import { LandingSection } from "@/components/site/landing/landing-section";
import { GITHUB_REPO_URL, RELEASES_URL } from "@/lib/release";

const appIncludes = [
  "4K 60fps recording and export",
  "No watermarks or time limits",
  "16:9, 9:16, and 1:1 from one take",
  "One-click silence cutting",
  "Timeline with zooms, text, and blur",
  "Local transcripts and speaker labels",
  "Separate raw source files on disk",
  "Local MCP server for agents",
  "Full-quality iPhone camera companion",
  "Automatic updates with Sparkle",
];

export function Pricing() {
  return (
    <LandingSection
      id="free"
      section="license"
      title="Free and open source."
      intro="Download the signed DMG or build BlitzRecorder from source on GitHub."
      action={null}
    >
      <div className="studio-panel overflow-hidden rounded-[20px] p-7 sm:p-11">
        <div className="grid gap-12 lg:grid-cols-[minmax(0,1fr)_minmax(0,1.05fr)] lg:items-start">
          <div>
            <p className="type-hero text-[clamp(4rem,8vw,6rem)] leading-none text-foreground">Free</p>
            <p className="mt-4 text-lg font-medium text-white/85">The full Mac app, licensed under AGPL-3.0.</p>
            <p className="mt-3 max-w-[44ch] text-[15px] leading-6 text-muted-foreground">
              Recording, editing, local transcripts, 4K 60fps export, and the local MCP server are all included
              without an account or license key. If you find it useful, leave a star on GitHub.
            </p>

            <div className="mt-8">
              <GetApp source="home_free_app" align="start" />
            </div>

            <div className="mt-6 flex flex-wrap items-center gap-x-6 gap-y-2 text-[13px] text-white/50">
              <a
                href={GITHUB_REPO_URL}
                target="_blank"
                rel="noopener"
                className="transition-colors hover:text-white"
              >
                Read the source on GitHub →
              </a>
              <a
                href={RELEASES_URL}
                target="_blank"
                rel="noopener"
                className="transition-colors hover:text-white"
              >
                All releases &amp; Windows Studio →
              </a>
            </div>
          </div>

          <div className="flex flex-col justify-between">
            <ul className="grid gap-x-6 gap-y-3 sm:grid-cols-2">
              {appIncludes.map((item) => (
                <li key={item} className="flex items-start gap-2.5 text-[14px] leading-5 text-white/80">
                  <Check className="mt-0.5 size-4 shrink-0 text-primary" strokeWidth={2.4} />
                  <span>{item}</span>
                </li>
              ))}
            </ul>

            <div className="mt-8 border-t border-white/[0.08] pt-6">
              <p className="text-[12px] text-white/45">Build from source</p>
              <pre className="mt-2 overflow-x-auto rounded-[10px] border border-white/[0.07] bg-[#09090b] px-4 py-3 font-mono text-[12px] leading-5 text-white/80">
                <code>{`git clone https://github.com/blitzreels/blitzrecorder.git\ncd blitzrecorder && ./script/build_and_run.sh run`}</code>
              </pre>
            </div>
          </div>
        </div>

        <div className="mt-10 border-t border-white/[0.08] pt-6 text-[14px] leading-6 text-white/55">
          <span className="font-medium text-white/85">Optional share links:</span> Connect your own Cloudflare R2
          bucket for free, or use our optional hosting at €9/month for 50 GB and 5 hours of uploads (cancel anytime
          from the app).
        </div>
      </div>
    </LandingSection>
  );
}
