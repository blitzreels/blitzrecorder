import Image from "next/image";
import { ArrowUpRight } from "lucide-react";
import { JourneySectionView } from "@/components/site/journey-markers";
import { GetApp } from "./get-app";
import { assets } from "@/lib/assets";
import { GITHUB_REPO_URL, RELEASES_URL } from "@/lib/release";
import styles from "./studio.module.css";

export function Pricing() {
  return (
    <section id="free" className={styles.closing}>
      <JourneySectionView area="landing" section="license" payload={{ page: "home" }} />
      <Image
        src={assets.macIcon}
        alt=""
        width={100}
        height={100}
        className="mx-auto size-20 rounded-[23%] sm:size-24"
      />
      <h2>Free and open source.</h2>
      <p>Record, edit, and export in 4K. No watermark, no subscription.</p>
      <JourneySectionView area="landing" section="closing" payload={{ page: "home" }} />
      <GetApp source="home_closing" align="center" />
      <div className={styles.sources}>
        <a href={GITHUB_REPO_URL} target="_blank" rel="noopener">
          Source code <ArrowUpRight size={14} />
        </a>
        <a href={RELEASES_URL} target="_blank" rel="noopener">
          All releases <ArrowUpRight size={14} />
        </a>
      </div>
      <p className={styles.hosting}>
        For share links, connect your own Cloudflare R2 bucket or use optional hosting at €9/month for 50 GB and 5
        hours of uploads.
      </p>
    </section>
  );
}
