import { JourneySectionView } from "@/components/site/journey-markers";
import { FilmButton } from "@/components/site/landing/film-modal";
import { GetApp } from "@/components/site/landing/get-app";
import { StudioMockup } from "@/components/site/studio-mockup";
import { Section } from "@/components/ui/layout";

const specs = [
  { value: "4K 60fps", label: "No watermark or time limit" },
  { value: "Native Swift", label: "Metal-accelerated, not Electron" },
  { value: "Separate tracks", label: "Screen, camera, mic, and Mac audio" },
  { value: "40+ releases", label: "Shipped in public on GitHub" },
  { value: "No telemetry", label: "No analytics or crash SDKs" },
];

export function Hero() {
  return (
    <div className="overflow-x-clip">
      <Section width="page" className="pt-28 pb-16 sm:pt-36 sm:pb-24">
        <JourneySectionView area="landing" section="hero" payload={{ page: "home" }} />

        <div className="mx-auto flex max-w-[60rem] flex-col items-center text-center">
          <h1 className="type-hero text-[clamp(2.55rem,5.5vw,4.75rem)] leading-[1.02]">
            <span className="block sm:whitespace-nowrap">Record, cut, and export in 4K.</span>
            <span className="mt-1 block text-white/50 sm:whitespace-nowrap">Free and open source.</span>
          </h1>

          <p className="mt-6 max-w-[50ch] text-base leading-7 text-pretty text-muted-foreground sm:text-[19px] sm:leading-8">
            A native Swift app for recording your screen and camera on Mac. Edit on a multi-track timeline, cut
            pauses in one click, transcribe locally, and use your iPhone as a camera.
          </p>

          <div className="mt-9">
            <GetApp source="home_hero" align="center" extra={<FilmButton source="hero" />} />
          </div>
        </div>

        <StudioMockup className="mt-14 ml-2 w-[160vw] max-w-none sm:mx-0 sm:mt-16 sm:w-full" priority />

        <dl className="mt-14 grid grid-cols-2 gap-x-8 gap-y-6 border-t border-white/[0.08] pt-8 sm:mt-16 sm:grid-cols-3 lg:grid-cols-5">
          {specs.map((spec) => (
            <div key={spec.value}>
              <dt className="text-[14px] font-semibold tracking-[-0.01em] text-foreground">{spec.value}</dt>
              <dd className="mt-1 text-[13px] leading-5 text-white/50">{spec.label}</dd>
            </div>
          ))}
        </dl>
      </Section>
    </div>
  );
}
