import { JourneySectionView } from "@/components/site/journey-markers";
import { FilmButton } from "./film-modal";
import { GetApp } from "./get-app";
import { Tour } from "./tour";
import styles from "./tour.module.css";

export function Hero() {
  return (
    <div className={styles.opening}>
      <div className={styles.landscape} aria-hidden="true" />
      <section className={styles.hero}>
        <JourneySectionView area="landing" section="hero" payload={{ page: "home" }} />
        <h1>
          Screen recordings <br />
          worth sharing.
        </h1>
        <p>
          Record your screen and camera, cut the pauses, and zoom in on every click. Free and open source for Mac.
        </p>
        <GetApp source="home_hero" align="center" extra={<FilmButton source="hero" />} />
      </section>
      <Tour />
    </div>
  );
}
