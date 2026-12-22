// video-hls.js
import { initRenderLayers, resetVideoFade } from './video-render.js';

// -----------------------------
// INTERNAL P5 INSTANCE
// -----------------------------
export let awrWeb = null;

export function bindVideoP5(p) {
  awrWeb = p;
}

// -----------------------------
// VIDEO STATE
// -----------------------------
export let bgVideoEl;
export let hlsInstance = null;
export let videoReady = false;
export let bgPosterImg = null;

// Watchdog state synchronization flags
export let isRecoveringFromStall = false;
let watchdogFrozenSince = null;


// -----------------------------
// MOBILE / DESKTOP SETUP SELECTION
// -----------------------------
export const isMobile =
  /Android|iPhone|iPad|iPod|Opera Mini|IEMobile/i.test(navigator.userAgent);

// Direct desktop to your pristine 4K copy stream path
const VIDEO_URL = "/stream/index.m3u8?v=" + Date.now();
const POSTER_URL = "/background-poster.png";

// -----------------------------
// PRELOAD
// -----------------------------
export async function preloadVideoAssets() {
  bgPosterImg = await awrWeb.loadImage(POSTER_URL + '?v=' + Date.now());
}

// -----------------------------
// INIT (with DOM-ready + retry)
// -----------------------------
export function initVideoSystem() {
  console.log("initVideoSystem() called");

  if (document.readyState !== "complete" && document.readyState !== "interactive") {
    console.log("DOM not ready — retrying initVideoSystem()");
    return setTimeout(initVideoSystem, 50);
  }

  // Initialize independent graphics surfaces for the canvas sketches
  initRenderLayers(awrWeb);

  // ----------------------------------------------------
  // MOBILE FALLBACK DUAL-BUFFER FILE RELOADER LOOP
  // ----------------------------------------------------
  if (isMobile) {
    console.log("Mobile device detected: Activating Sequential Cross-Dissolve Chain");

    videoReady = true;

    import('./video-render.js').then((renderModule) => {
      console.log("Render module mapped.");

      // Track the latest timestamp to defeat out-of-order network race conditions
      let latestRenderedTimestamp = 0;

      function fetchNextMobileFrame() {
        const fetchStart = performance.now();
        const requestTimestamp = Date.now();
        const cacheBustUrl = POSTER_URL + '?v=' + requestTimestamp;

        awrWeb.loadImage(
          cacheBustUrl,
          (freshPoster) => {
            const elapsed = performance.now() - fetchStart;
            const nextDelay = Math.max(50, 500 - elapsed);

            if (requestTimestamp < latestRenderedTimestamp) {
              console.warn("Discarding out-of-order network frame to prevent time-travel glitch");
              setTimeout(fetchNextMobileFrame, nextDelay);
              return;
            }

            if (freshPoster) {
              latestRenderedTimestamp = requestTimestamp;
              bgPosterImg = freshPoster;
              renderModule.stageNextMobileFrame(freshPoster);
            }

            setTimeout(fetchNextMobileFrame, nextDelay);
          },
          (err) => {
            console.warn("Mobile packet fetch slip, retrying...", err);
            setTimeout(fetchNextMobileFrame, 500);
          }
        );
      }

      fetchNextMobileFrame();

    }).catch(err => console.error("Mobile graphics mapping failure", err));

    return;
  }

  // ----------------------------------------------------
  // DESKTOP PIPELINE CODE PATH
  // ----------------------------------------------------
  bgVideoEl = document.getElementById("bg-video");

  if (!bgVideoEl) {
    console.warn("bgVideoEl not found — retrying initVideoSystem()");
    return setTimeout(initVideoSystem, 50);
  }

  bgVideoEl.muted = true;
  bgVideoEl.defaultMuted = true;
  bgVideoEl.setAttribute('playsinline', '');

  console.log("initVideoSystem(): Desktop video element found:", bgVideoEl);

  setupVideoEvents();
  setupHLS();

  document.addEventListener("visibilitychange", () => {
    if (document.visibilityState !== "visible" || !bgVideoEl) return;
    console.log("Tab visible — syncing to live stream");

    const livePos = hlsInstance?.liveSyncPosition;
    const behindLive =
      livePos != null && isFinite(livePos) && Math.abs(livePos - bgVideoEl.currentTime) > 8;

    if (!hlsInstance || behindLive || bgVideoEl.readyState < 3) {
      console.log("Reinitialising HLS at live edge after tab switch");
      watchdogFrozenSince = null;
      isRecoveringFromStall = false;
      if (hlsInstance) {
        hlsInstance.destroy();
        hlsInstance = null;
      }
      videoReady = false;
      setupHLS();
      return;
    }

    hlsInstance.startLoad(-1);
    if (bgVideoEl.paused) {
      bgVideoEl.play().catch(err => console.warn("play() after visibility:", err));
    }
  });

  let watchdogLastTime = -1;
  setInterval(() => {
    if (!bgVideoEl || !videoReady || document.hidden) return;

    if (bgVideoEl.ended) {
      console.warn("Video watchdog: ended state, reinitialising HLS");
      watchdogFrozenSince = null;
      isRecoveringFromStall = false;
      if (hlsInstance) {
        hlsInstance.destroy();
        hlsInstance = null;
      }
      videoReady = false;
      setupHLS();
      return;
    }

    if (bgVideoEl.paused) {
      watchdogFrozenSince = null;
      watchdogLastTime = bgVideoEl.currentTime;
      return;
    }

    const ct = bgVideoEl.currentTime;
    if (ct === watchdogLastTime) {
      if (watchdogFrozenSince === null) {
        watchdogFrozenSince = Date.now();
      } else if (Date.now() - watchdogFrozenSince > 4000) {
        console.warn("Video watchdog: frozen for >4s, reinitialising HLS");
        watchdogFrozenSince = null;
        isRecoveringFromStall = false;
        if (hlsInstance) {
          hlsInstance.destroy();
          hlsInstance = null;
        }
        videoReady = false;
        setupHLS();
      }
    } else {
      watchdogFrozenSince = null;
      isRecoveringFromStall = false;
      watchdogLastTime = ct;
    }
  }, 1000);
}

// -----------------------------
// VIDEO EVENTS (DESKTOP ONLY)
// -----------------------------
function setupVideoEvents() {
  bgVideoEl.loop = false;

  bgVideoEl.addEventListener("ended", () => {
    console.warn("Video ended — reinitialising HLS");
    if (hlsInstance) {
      hlsInstance.destroy();
      hlsInstance = null;
    }
    videoReady = false;
    setupHLS();
  });

  let stalledTimer = null;
  let dynamicPauseDebounce = null;

  const recoverStall = () => {
    if (stalledTimer || document.hidden) return;
    isRecoveringFromStall = true;
    stalledTimer = setTimeout(() => {
      stalledTimer = null;
      if (!bgVideoEl || bgVideoEl.ended || document.hidden) {
        isRecoveringFromStall = false;
        return;
      }
      console.warn("Video stall recovery triggered");
      if (hlsInstance) {
        hlsInstance.startLoad(-1);
      }
      bgVideoEl.play()
        .then(() => { isRecoveringFromStall = false; })
        .catch(err => {
          console.warn("Stall recovery play() failed:", err);
          isRecoveringFromStall = false;
        });
    }, 2500);
  };

  bgVideoEl.addEventListener("stalled", () => {
    console.warn("Video event: stalled — paused=" + bgVideoEl.paused + " ended=" + bgVideoEl.ended + " t=" + bgVideoEl.currentTime.toFixed(2));
    recoverStall();
  });

  bgVideoEl.addEventListener("waiting", () => {
    console.warn("Video event: waiting — paused=" + bgVideoEl.paused + " ended=" + bgVideoEl.ended + " t=" + bgVideoEl.currentTime.toFixed(2));
    recoverStall();
  });

  bgVideoEl.addEventListener("playing", () => {
    isRecoveringFromStall = false;
    watchdogFrozenSince = null;
    if (stalledTimer) {
      clearTimeout(stalledTimer);
      stalledTimer = null;
    }
    if (dynamicPauseDebounce) {
      clearTimeout(dynamicPauseDebounce);
      dynamicPauseDebounce = null;
    }
  });

  bgVideoEl.addEventListener("pause", () => {
    if (document.hidden || bgVideoEl.ended || isRecoveringFromStall) return;

    console.warn("Video event: pause intercepted — ended=" + bgVideoEl.ended + " t=" + bgVideoEl.currentTime.toFixed(2));
    if (!dynamicPauseDebounce) {
      dynamicPauseDebounce = setTimeout(() => {
        dynamicPauseDebounce = null;
        if (!bgVideoEl || !bgVideoEl.paused || document.hidden) return;
        console.log("Watchdog: Resolving unintended layout background pause — forcing play");
        bgVideoEl.play().catch(err => console.warn("Watchdog dynamic pause override failed:", err));
      }, 150);
    }
  });
}

// -----------------------------
// HLS INITIALIZATION ENGINE (DESKTOP ONLY)
// -----------------------------
function setupHLS() {
  const HlsGlobal = window.Hls;
  if (!HlsGlobal) {
    setTimeout(setupHLS, 50);
    return;
  }
  if (HlsGlobal.isSupported()) {
    console.log("Using Desktop HLS.js engine wrapper");
    resetVideoFade();

    const hlsConfig = {
      enableWorker: true,
      lowLatencyMode: false,
      liveSyncDurationCount: 2,
      liveMaxLatencyDurationCount: 4,
      maxBufferLength: 6,
      maxMaxBufferLength: 12,
      maxBufferSize: 50 * 1000 * 1000,
      maxFragLookUpTolerance: 0.5,
      maxBufferHole: 0.5,
      lowBufferWatchdogPeriod: 0.5,
      highBufferWatchdogPeriod: 2
    };

    hlsInstance = new HlsGlobal(hlsConfig);
    hlsInstance.loadSource(VIDEO_URL);
    hlsInstance.attachMedia(bgVideoEl);

    hlsInstance.on(HlsGlobal.Events.MANIFEST_PARSED, () => {
      console.log("setupHLS(): HlsGlobal manifest parsed successfully.");
      videoReady = true;
      bgVideoEl.play().catch(err => console.warn("Initial active HLS play failed:", err));
    });

    hlsInstance.on(HlsGlobal.Events.ERROR, (event, data) => {
      if (data.fatal) {
        console.warn("Fatal HLS error encountered:", data.details);
        switch (data.type) {
          case HlsGlobal.ErrorTypes.NETWORK_ERROR:
            hlsInstance.startLoad();
            break;
          case HlsGlobal.ErrorTypes.MEDIA_ERROR:
            hlsInstance.recoverMediaError();
            break;
          default:
            if (hlsInstance) {
              hlsInstance.destroy();
              hlsInstance = null;
            }
            videoReady = false;
            setupHLS();
            break;
        }
      }
    });
  }
}
