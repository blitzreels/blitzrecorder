import type { ReactNode } from "react";
import { JourneySectionView } from "@/components/site/journey-markers";
import { Section } from "@/components/ui/layout";

/**
 * Every landing section shares the same architectural frame: one 1120px column,
 * disciplined vertical rhythm, a clear title and outcome line, then the proof.
 */
export function LandingSection({
  id,
  section,
  title,
  intro,
  action,
  children,
}: {
  id: string;
  section: string;
  title: ReactNode;
  intro: ReactNode;
  action: ReactNode | null;
  children: ReactNode;
}) {
  return (
    <Section id={id} width="page" className="scroll-mt-16 py-14 sm:py-20">
      <JourneySectionView area="landing" section={section} payload={{ page: "home" }} />
      <div className="grid items-end gap-4 border-t border-white/12 pt-8 md:grid-cols-[1.1fr_1fr] md:gap-16">
        <h2 className="type-title text-[clamp(2.15rem,4.2vw,3.6rem)]">{title}</h2>
        <p className="max-w-[52ch] text-base leading-7 text-pretty text-muted-foreground">{intro}</p>
        {action ? <div className="mt-9 flex w-full justify-center">{action}</div> : null}
      </div>
      <div className="mt-8 sm:mt-11">{children}</div>
    </Section>
  );
}
