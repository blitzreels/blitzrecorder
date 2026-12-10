import { NotifyForm } from "@/components/site/notify-form";
import { LandingSection } from "@/components/site/landing/landing-section";
import { IPhone, ScreenVideo } from "@/components/site/devices";
import { realVideos } from "@/lib/assets";

const cameraPoints = [
  {
    title: "Records full-quality on the iPhone",
    text: "Continuity Camera sends a compressed stream. BlitzRecorder Camera records on the iPhone at full quality, then transfers the file into your take when you stop.",
  },
  {
    title: "Framed and controlled from your Mac",
    text: "Watch a live preview at your desk and adjust supported camera settings without getting up.",
  },
  {
    title: "Pairs over your local network",
    text: "Enter a six-digit code on the same Wi-Fi network. Interrupted transfers resume automatically.",
  },
];

export function CameraChapter() {
  return (
    <LandingSection
      id="camera"
      section="camera"
      title="Use your iPhone as a Mac camera."
      intro="Record at full quality on the iPhone you already own, while framing the shot from your Mac."
      action={null}
    >
      <div className="studio-panel grid items-center gap-10 overflow-hidden rounded-[20px] p-7 sm:p-11 lg:grid-cols-[minmax(0,1.15fr)_minmax(0,0.85fr)]">
        <div className="flex flex-col gap-8">
          <ul className="divide-y divide-white/[0.07]">
            {cameraPoints.map(({ title, text }) => (
              <li key={title} className="py-5 first:pt-0 last:pb-0">
                <h3 className="text-[16px] font-semibold tracking-[-0.01em] text-foreground">{title}</h3>
                <p className="mt-1.5 text-[14px] leading-6 text-muted-foreground">{text}</p>
              </li>
            ))}
          </ul>

          <div className="border-t border-white/[0.08] pt-6">
            <p className="mb-3 text-[13px] text-white/55">
              The iPhone app (iOS 18+) is in testing. Leave your email for the release link.
            </p>
            <NotifyForm
              source="ios_beta_home"
              cta="Notify me on launch"
              success="You're on the list. We'll email you once."
            />
          </div>
        </div>

        <div className="grid place-items-center py-2">
          <Phone className="w-[min(260px,64vw)]" />
        </div>
      </div>
    </LandingSection>
  );
}

/** BlitzRecorder Camera on an iPhone: the live viewfinder with the Mac link and the record control. */
export function Phone({ className }: { className: string }) {
  return (
    <IPhone className={className}>
      <ScreenVideo
        src={realVideos.shortTalk.src}
        poster={realVideos.shortTalk.poster}
        label="The iPhone viewfinder in BlitzRecorder Camera"
        className=""
      />
      <div className="absolute inset-x-3 top-[9%] flex justify-center">
        <span className="rounded-full bg-black/55 px-2.5 py-1 text-[10px] font-medium text-white/90 backdrop-blur">
          Connected to Mac
        </span>
      </div>
      <div className="absolute inset-x-0 bottom-[5%] flex flex-col items-center gap-2.5">
        <span className="grid size-11 place-items-center rounded-full border-[3px] border-white/90">
          <span className="size-4 rounded-[4px] bg-record" />
        </span>
      </div>
    </IPhone>
  );
}
