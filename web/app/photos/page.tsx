import type { Metadata } from "next";
import Link from "next/link";
import { PageHead } from "@/components/Chrome";
import { Mark } from "@/components/Mark";
import { Shot } from "@/components/Shot";

export const metadata: Metadata = {
  title: "Photos",
  description:
    "Choose the best pictures of a shoot, edit light and color, change only the sky or a person, and save new JPEGs. On Windows and Mac. Your original photos are never changed.",
};

const css = (c: string) => ({ "--c": `var(--c-${c})` }) as React.CSSProperties;

export default function Photos() {
  return (
    <>
      <PageHead eyebrow="Photos" title="Choose and edit the photos of a shoot">
        <p className="lede">
          Open a folder, find the best pictures, make them look right and save new JPEGs. It is part of ClipForge, next
          to the videos.
        </p>
        <p className="legend">
          <Mark where="computer" /> Windows and Mac. On Android, ClipForge is for videos.
        </p>
      </PageHead>

      <div className="wrap">
        <section className="band" aria-labelledby="safe">
          <h2 id="safe">Your originals are safe</h2>
          <div className="grid c3">
            <div className="card" style={css("photo")}>
              <h3>Only read</h3>
              <p>ClipForge never writes into a photo and puts nothing next to it. Every edit can be undone, also tomorrow.</p>
            </div>
            <div className="card" style={css("music")}>
              <h3>No library</h3>
              <p>Your photos stay in your folder. There is nothing to import and nothing is copied somewhere else.</p>
            </div>
            <div className="card" style={css("caption")}>
              <h3>Nothing uploaded</h3>
              <p>
                It all happens on your computer, also finding faces. The details are on the{" "}
                <Link href="/privacy#photos">privacy page</Link>.
              </p>
            </div>
          </div>
        </section>

        <section className="band" aria-labelledby="choose">
          <h2 id="choose">Choose the best</h2>
          <p className="prose">
            Go through the photos with the arrow keys. Give stars with 1 to 5, press X for the ones you do not want, and
            show only the best. Colors, labels, albums and keywords are there too. A Nikon RAW file and its JPEG count as
            one photo. Rejected photos are only marked; one button moves them to the Recycle Bin, after a question.
          </p>
          <Shot name="photos_grid" caption="All photos of a folder, with stars. These are drawn landscapes, no real place." />
          <div style={{ marginTop: 24 }}>
            <Shot name="photos_compare" caption="Two photos next to each other: zoom and move both at once." />
          </div>
        </section>

        <section className="band" aria-labelledby="edit">
          <h2 id="edit">Edit the light and the color</h2>
          <p className="prose">
            Shadows, Saturation and Clarity come first, because they are used most. Exposure, Contrast, Highlights,
            Temperature and the others are in groups below. Crop and straighten, look at before and after, and copy the
            edits of one photo to a hundred others.
          </p>
          <div className="ba">
            <div>
              <p className="label">Before</p>
              <Shot name="photos_edit_before" sizes="(max-width: 700px) 100vw, 500px" />
            </div>
            <div>
              <p className="label">Shadows, Saturation, Clarity, Exposure</p>
              <Shot name="photos_edit" sizes="(max-width: 700px) 100vw, 500px" />
            </div>
          </div>
        </section>

        <section className="band" aria-labelledby="parts">
          <h2 id="parts">Change only a part</h2>
          <ul className="prose">
            <li>
              <b>Sky, Grass and Snow</b> are found for you. A person or a thing: drag a box around it.
            </li>
            <li>
              <b>Brush, Gradient and Circle</b> for everything else.
            </li>
            <li>
              <b>Softer skin, Whiter teeth, Brighter eyes and Blur the background</b> have a button each.
            </li>
            <li>
              <b>Spots</b> removes what should not be there, or puts a thing in twice.
            </li>
            <li>
              <b>HDR</b> makes one photo from several, darker and brighter ones.
            </li>
          </ul>
          <Shot name="photos_sky" caption="The sky, found by itself and shown in red. The sliders at the right change only that part." />
        </section>

        <section className="band" aria-labelledby="save">
          <h2 id="save">Save, or put them into a video</h2>
          <div className="grid c2">
            <div className="card" style={css("photo")}>
              <h3>New JPEGs</h3>
              <p>
                <b>Social media</b> size or <b>Full size</b>, with your name in the corner if you like. A file that
                exists is never overwritten. The place where a photo was taken is left out.
              </p>
            </div>
            <div className="card" style={css("video")}>
              <h3>In a video</h3>
              <p>
                <b>Put in a video…</b> takes the photos and their edits into a video. There, <b>Edit in Photos</b> opens
                one again; when you come back, the new picture is in the same spot.
              </p>
            </div>
          </div>
          <div className="buttons">
            <Link className="button" href="/walkthrough#photos">
              Photos, step by step
            </Link>
            <Link className="button quiet" href="/help/photos">
              Read the help
            </Link>
            <Link className="button quiet" href="/install">
              Install ClipForge
            </Link>
          </div>
        </section>

        <section className="band" aria-labelledby="not">
          <h2 id="not">What it does not do yet</h2>
          <ul className="prose">
            <li>Nikon RAW files saved with &quot;High Efficiency&quot; cannot be edited yet. Lossless compression works.</li>
            <li>RAW files of other cameras are not opened. JPEG files work from any camera.</li>
            <li>A sky cannot be exchanged for another one.</li>
            <li>It does not run on phones.</li>
          </ul>
        </section>
      </div>
    </>
  );
}
