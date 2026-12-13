import { Plus } from "lucide-react";
import { JourneySectionView } from "@/components/site/journey-markers";
import { Section } from "@/components/ui/layout";
import { faqs } from "@/lib/content";
import styles from "./studio.module.css";

export function Faq() {
  return (
    <Section id="faq" width="page" className={styles.questions}>
      <JourneySectionView area="landing" section="faq" payload={{ page: "home" }} />
      <h2 className="type-title text-[clamp(2.15rem,4vw,3.55rem)]">Before you download.</h2>
      <div>
        {faqs.map((item) => (
          <details className={styles.details} key={item.q}>
            <summary>
              {item.q}
              <Plus size={20} />
            </summary>
            <p className="max-w-[62ch] text-[16px] leading-7 text-white/70">{item.a}</p>
          </details>
        ))}
      </div>
    </Section>
  );
}
