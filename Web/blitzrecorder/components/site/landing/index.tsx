import styles from "./tour.module.css";
import { SiteFooter } from "@/components/site/site-footer";
import { SiteNav } from "@/components/site/site-nav";
import { JourneyPageView } from "@/components/site/journey-markers";
import { LoopingVideos } from "@/components/site/looping-videos";
import { CameraChapter } from "@/components/site/landing/camera-chapter";
import { CheckoutReturnTracker } from "@/components/site/landing/checkout-return-tracker";
import { Comparison } from "@/components/site/landing/comparison";
import { EditChapter } from "@/components/site/landing/edit-chapter";
import { Faq } from "@/components/site/landing/faq";
import { FeaturesBento } from "@/components/site/landing/features-bento";
import { FormatStudio } from "@/components/site/landing/format-studio";
import { Hero } from "@/components/site/landing/hero";
import { Pricing } from "@/components/site/landing/pricing";

export function Landing() {
  return (
    <div className={styles.page}>
      <CheckoutReturnTracker />
      <JourneyPageView
        area="landing"
        eventName="landing_page_viewed"
        payload={{ page: "home", open_source: true }}
      />
      <SiteNav />
      <LoopingVideos />
      <main>
        <Hero />
        <FormatStudio />
        <EditChapter />
        <CameraChapter />
        <FeaturesBento />
        <Comparison />
        <Faq />
        <Pricing />
      </main>
      <SiteFooter downloads={{ kind: "internal", href: "#free", label: "Desktop downloads" }} />
    </div>
  );
}
