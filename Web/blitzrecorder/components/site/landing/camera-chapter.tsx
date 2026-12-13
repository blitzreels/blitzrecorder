import { NotifyForm } from "@/components/site/notify-form";
import { JourneySectionView } from "@/components/site/journey-markers";
import { Section } from "@/components/ui/layout";
import { MadeWith } from "./made-with";
import styles from "./studio.module.css";
import { IPhone, ScreenVideo } from "@/components/site/devices";
import { realVideos } from "@/lib/assets";

export function CameraChapter() {
  return (
    <Section id="camera" width="page" className={styles.companion}>
      <JourneySectionView area="landing" section="camera" payload={{ page: "home" }} />
      <div className={styles.intro}>
        <h2>Film with your iPhone.</h2>
        <p>
          Frame the shot from your Mac. BlitzRecorder Camera records at full quality on your iPhone, then sends the
          file over Wi-Fi when you stop.
        </p>
        <p>See how camera and screen tracks fit together in three Shorts exported from the Mac app.</p>
        <div className="mt-8 border-t border-white/10 pt-5">
          <div className="mb-4 text-sm text-white/65">The iPhone companion is in testing for iOS 18 and later.</div>
          <NotifyForm
            source="ios_beta_home"
            cta="Notify me on launch"
            success="You're on the list. We'll email you once."
          />
        </div>
      </div>
      <MadeWith />
    </Section>
  );
}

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
