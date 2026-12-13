import type { StaticImageData } from "next/image";
import { assets } from "@/lib/assets";

export const ALGOMAX_URL = "https://algomax.fr";

export const requirements = {
  macos: "macOS 15 Sequoia or later",
  ios: "iOS 18 or later",
};

/** Shown next to the Mac download. The DMG is a universal build. */
export const macCompatibility = "macOS 15 Sequoia or later · Apple silicon and Intel";

export type FaqItem = { q: string; a: string };

export const faqs: FaqItem[] = [
  {
    q: "Is it really free? What's the catch?",
    a: "Recording, editing, silence cutting, local transcription, 4K 60fps export, and the local MCP server are all free, with no watermark and no account. The only paid option is managed hosting if you want us to host share links.",
  },
  {
    q: "Why make it open source?",
    a: "BlitzRecorder is developed in public under AGPL-3.0 so you can inspect the code, build it yourself, and keep using your recordings without worrying about paywalls or shutdowns. Over 40 releases have shipped on GitHub since June 2026.",
  },
  {
    q: "Where do my recordings and transcripts go?",
    a: "To a folder on your Mac, with screen, camera, mic, and system audio saved as separate files. The app has no analytics or crash-reporting SDK, and nothing uploads unless you share a link.",
  },
  {
    q: "Can I use my videos for work?",
    a: "Yes. Your videos are yours. The AGPL-3.0 license covers the app's code, not what you record or publish with it.",
  },
  {
    q: "How does the local MCP server work?",
    a: "While BlitzRecorder is open, it listens on http://127.0.0.1:18473/mcp (loopback only). You can connect Claude Code or Codex to list projects, read local transcripts, and queue MP4 exports.",
  },
  {
    q: "Can I use BlitzRecorder on Windows, Linux, or iPhone?",
    a: "The full recorder and editor run on macOS 15 or later (Apple silicon and Intel). Windows and Linux are coming soon. The iPhone camera companion is in testing for iOS 18 and later.",
  },
];

export type ProductScreen = { title: string; text: string };

export const landingSteps: ProductScreen[] = [
  {
    title: "Download and open.",
    text: "Free, with no account. Allow screen, camera and mic access once.",
  },
  {
    title: "Record one take.",
    text: "Your screen and your face together, already framed for YouTube or Shorts.",
  },
  {
    title: "Cut and post.",
    text: "Cut the pauses in one click, then export in 4K or share a link.",
  },
];

export type ProductPageData = {
  key: "ios" | "macos";
  eyebrow: string;
  appName: string;
  tagline: string;
  hero: string;
  icon: StaticImageData;
  copyTitle: string;
  copy: string;
  bullets: string[];
  requirement: string;
  screensTitle: string;
  screens: ProductScreen[];
};

export const pages: Record<"ios" | "macos", ProductPageData> = {
  ios: {
    key: "ios",
    eyebrow: "iPhone app",
    appName: "BlitzRecorder Camera",
    tagline: "Your iPhone, as a Mac camera",
    hero: "Turn your iPhone into the studio camera for BlitzRecorder on your Mac. Full quality, framed from your desk.",
    icon: assets.iosIcon,
    copyTitle: "Record with the camera you already own.",
    copy:
      "Continuity Camera streams a compressed feed to your Mac. BlitzRecorder Camera records on the iPhone at full quality and sends a separate live preview, so you frame the shot from your desk and keep the sharp file.",
    bullets: [
      "Pairs over your local network with a six-digit code.",
      "Records the full-quality file on the iPhone.",
      "Camera controls and preview live on the Mac.",
      "The file moves into your take when you stop.",
    ],
    requirement: requirements.ios,
    screensTitle: "How it works",
    screens: [
      {
        title: "Pair once.",
        text: "Open the app on your iPhone, pick it in BlitzRecorder, and type the six-digit code.",
      },
      {
        title: "Frame it from your desk.",
        text: "A live preview and the camera controls sit next to your recording on the Mac.",
      },
      {
        title: "Keep the full-quality file.",
        text: "The iPhone records on the device and sends the file to your Mac when you stop. Interrupted transfers resume.",
      },
    ],
  },
  macos: {
    key: "macos",
    eyebrow: "Mac app",
    appName: "BlitzRecorder",
    tagline: "Record and edit on your Mac",
    hero: "Record your screen and camera together, then edit the take on a timeline. It is free and open source, and your files stay on your Mac.",
    icon: assets.macIcon,
    copyTitle: "One app from the first take to the export.",
    copy:
      "Frame the shot in 9:16 or 16:9 before you press record. When you stop, the take opens on a timeline with every source on its own track, ready to cut, relayout, and export.",
    bullets: [
      "Screen, camera, microphone, and Mac audio in one take.",
      "Silence detection, text, zoom, and layouts in the editor.",
      "Transcripts with speakers, made on your Mac.",
      "Separate source files, so any take can be edited again.",
      "Optional share links with a transcript and chapters.",
    ],
    requirement: requirements.macos,
    screensTitle: "How it works",
    screens: [
      {
        title: "Frame the shot.",
        text: "Choose your screen, window, or app, add a camera, and pick a layout. The preview is the export.",
      },
      {
        title: "Record the take.",
        text: "Switch scenes while you talk. Screen, camera, and audio are saved as separate files.",
      },
      {
        title: "Edit on the timeline.",
        text: "Remove silences, adjust crops and layouts, add text and zoom, then read the transcript.",
      },
      {
        title: "Export or share.",
        text: "Export up to 4K at 60 fps and up to 2x speed, share a link with the transcript and chapters, or send the MP4 to BlitzReels for captions.",
      },
    ],
  },
};

export type LegalSection = { title: string; body: string };
export type LegalPageData = { eyebrow: string; title: string; intro: string; sections: LegalSection[] };

export const legalPages: Record<"terms" | "privacy" | "support", LegalPageData> = {
  terms: {
    eyebrow: "Updated September 28, 2026",
    title: "Terms of Use",
    intro:
      "These terms cover BlitzRecorder and BlitzRecorder Camera. If you download from the App Store, Apple's media services terms also apply.",
    sections: [
      {
        title: "Product",
        body:
          "BlitzRecorder is a Mac app for recording your screen, camera, and audio. BlitzRecorder Camera is an iPhone app that pairs with BlitzRecorder on your Mac. It lets you preview and control the iPhone camera, record on the iPhone, and send that video back to your Mac.",
      },
      {
        title: "License",
        body:
          "The Mac app is free. Version 0.15 and later includes all features without an account or app license key. The source is available under AGPL-3.0-only. Separate commercial source licenses are available by written agreement with the copyright holder.",
      },
      {
        title: "Optional video hosting",
        body:
          "Video hosting is a separate subscription at €9 per month, excluding any applicable tax. It includes 50 GB of storage for uploaded videos and streaming versions, 5 hours of new uploads per rolling 30 days, and streaming up to 1080p. A single video can use your whole upload allowance and storage. The Mac app and local exports remain free. Your subscription renews monthly until cancelled; cancel from the app's hosting settings before renewal to keep access through the paid period.",
      },
      {
        title: "Shared links and retention",
        body:
          "Anyone with a share link can view its video and the transcript, chapters, and description you include. You can revoke a link from the app. Links stop working when your subscription expires, and hosted video files are removed after 30 days without an active subscription. Keep your local exports as your own copies.",
      },
      {
        title: "User content",
        body:
          "You are responsible for what you record, save, publish, or share. Make sure you have the right to record the screens, voices, video, music, meetings, software, or anything else you capture.",
      },
      {
        title: "Acceptable use",
        body:
          "Do not use BlitzRecorder to break the law, infringe on someone's rights, record people without the consent you need, get around technical protections, or make harmful or abusive content.",
      },
      {
        title: "Support",
        body:
          "You can find help on the support page. For questions about these terms, email support@blitzreels.com.",
      },
    ],
  },
  privacy: {
    eyebrow: "Updated September 28, 2026",
    title: "Privacy Policy",
    intro:
      "This policy explains how BlitzRecorder and BlitzRecorder Camera handle your information.",
    sections: [
      {
        title: "Recording content",
        body:
          "BlitzRecorder records only the sources you pick, such as your screen, microphone, Mac audio, local camera, and paired iPhone camera. The files are created on your own devices and saved to the folder you choose.",
      },
      {
        title: "Hosted videos",
        body:
          "When you choose Share link, we upload your exported video and any included title, summary, transcript, chapters, and recording metadata. Cloudflare R2 stores the files and delivers streaming video; our processing server creates streaming versions. Neon stores account and video records, Vercel serves the sharing website, and Stripe handles subscription payments. Your hosting account belongs to BlitzRecorder. Resend delivers email sign-in codes from blitzrecorder.com. We store your email, hashed verification codes, and connection tokens to secure your account; verification records expire after one day. We do not receive or store your full payment card details.",
      },
      {
        title: "Sharing and deletion",
        body:
          "Shared videos and their included metadata are accessible to anyone who has the link. Revoke a link in the app to stop access. Hosted video files are removed after 30 days without an active subscription. For account deletion or questions about retained billing records, contact support@blitzreels.com.",
      },
      {
        title: "iPhone companion data",
        body:
          "BlitzRecorder Camera uses your local network to pair with your Mac. It sends a preview to your Mac, receives camera controls, and transfers the recorded video back to your Mac.",
      },
      {
        title: "License checks",
        body:
          "BlitzRecorder 0.15 and later does not issue or validate app license keys. If you use an older version and request a legacy key on this website, we store your email and license record. Older paid keys may still be checked against Stripe payment status. A BlitzReels account is used only when you choose its optional upload integration. Video hosting uses a separate BlitzRecorder account.",
      },
      {
        title: "Permissions",
        body:
          "The apps ask only for the permissions they need: screen recording, camera, microphone, local network, speech recognition, and access to files you choose.",
      },
      {
        title: "Data sharing",
        body:
          "We do not sell your personal information. Recordings stay on your devices unless you choose to share them. If you claim a license, we store the email you entered and the license record. Historical Stripe purchases keep their payment records at Stripe.",
      },
      {
        title: "Website analytics",
        body:
          "The BlitzRecorder website uses DataFast to measure page visits, license claims, and basic conversion metadata. The native Mac and iPhone apps do not include a DataFast or analytics SDK.",
      },
      {
        title: "Diagnostics and feedback",
        body:
          "BlitzRecorder does not include an analytics SDK or crash-reporting SDK. If you need help, you can copy diagnostics from the Help menu and choose what to paste into a GitHub issue or support email.",
      },
      {
        title: "Contact",
        body: "For privacy questions, email support@blitzreels.com.",
      },
    ],
  },
  support: {
    eyebrow: "Help and setup",
    title: "Support",
    intro:
      "BlitzRecorder runs on your Mac and pairs with the BlitzRecorder Camera app on your iPhone over your local network.",
    sections: [
      {
        title: "Pair an iPhone camera",
        body:
          "Open BlitzRecorder Camera on your iPhone and keep it on the same network as your Mac. In BlitzRecorder, pick your iPhone, then type the six-digit code shown on the phone.",
      },
      {
        title: "License",
        body:
          "Update to BlitzRecorder 0.15 or later to use every feature without a key. The /license page can still provide keys for older versions. If an export fails, check macOS permissions, available disk space, and whether the source media still exists.",
      },
      {
        title: "Permissions",
        body:
          "If recording or pairing does not work, open Settings on your Mac and iPhone. Check that screen recording, camera, microphone, speech recognition, local network, and file access are allowed.",
      },
      {
        title: "Contact",
        body:
          "Email support@blitzreels.com. On Mac, use Help -> Copy Diagnostics if you want to include app version, macOS version, chip architecture, permission state, and current recording settings. Diagnostics are copied to your clipboard and are not sent automatically.",
      },
    ],
  },
};
