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
    <Section id={id} width="page" className="scroll-mt-24 py-20 sm:py-28">
      <JourneySectionView area="landing" section={section} payload={{ page: "home" }} />
      <div className="mx-auto flex max-w-[46rem] flex-col items-center text-center">
        <h2 className="type-title text-[clamp(2.25rem,4.4vw,3.65rem)]">{title}</h2>
        <p className="mt-5 max-w-[48ch] text-base leading-7 text-pretty text-muted-foreground sm:text-lg sm:leading-8">
          {intro}
        </p>
        {action ? <div className="mt-9 flex w-full justify-center">{action}</div> : null}
      </div>
      <div className="mt-14 sm:mt-16">{children}</div>
    </Section>
  );
}
