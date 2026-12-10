import Image from "next/image";
import { JourneySectionView } from "@/components/site/journey-markers";
import { GetApp } from "@/components/site/landing/get-app";
import { Section } from "@/components/ui/layout";
import { assets } from "@/lib/assets";

export function Closing() {
  return (
    <Section width="page" className="flex flex-col items-center py-20 text-center sm:py-28">
      <JourneySectionView area="landing" section="closing" payload={{ page: "home" }} />
      <Image src={assets.macIcon} alt="" width={96} height={96} className="size-20 rounded-[22.5%] sm:size-24" />
      <h2 className="type-hero mt-8 max-w-[16ch] text-[clamp(2.4rem,5.4vw,4.5rem)]">
        Record your next video today.
      </h2>
      <p className="mt-5 max-w-[44ch] text-base leading-7 text-pretty text-muted-foreground sm:text-lg">
        Free on macOS, open source on GitHub.
      </p>
      <div className="mt-10">
        <GetApp source="home_closing" align="center" />
      </div>
    </Section>
  );
}
