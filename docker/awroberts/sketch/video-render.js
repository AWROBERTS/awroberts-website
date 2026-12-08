// video-render.js

// ----------------------------------------------------
// PATHTYPE INTERCEPTOR (Silences readback warnings)
// ----------------------------------------------------
(function() {
  const originalGetContext = HTMLCanvasElement.prototype.getContext;
  HTMLCanvasElement.prototype.getContext = function(type, attributes) {
    if (type === '2d') {
      attributes = attributes || {};
      attributes.willReadFrequently = true;
    }
    return originalGetContext.call(this, type, attributes);
  };
})();

import { bgVideoEl, videoReady, bgPosterImg, awrWeb, isMobile } from './video-hls.js';

// ----------------------------------------------------
// RENDER ENGINE ARCHITECTURE STATE
// ----------------------------------------------------
let videoFadeStart = null;
const videoFadeDuration = 1200;

let videoSourceCanvas = null;
let videoSourceCtx = null;
let videoSourceReady = false;
let videoSourceWidth = 0;
let videoSourceHeight = 0;

let videoLayer = null;
let videoLayerCtx = null;
let videoLayerReady = false;

let lastVideoTime = -1;
let hasVideoFrame = false;

function getTargetPixelDensity() {
  return Math.min(window.devicePixelRatio || 1, 2);
}

// ----------------------------------------------------
// CODESPACE INITIALIZATION PIPELINE
// ----------------------------------------------------
export function initRenderLayers(p5Instance) {
  videoSourceCanvas = document.createElement("canvas");
  videoSourceCtx = videoSourceCanvas.getContext("2d", { alpha: false });
  videoSourceReady = true;

  videoLayer = p5Instance.createGraphics(p5Instance.windowWidth, p5Instance.windowHeight);
  videoLayer.pixelDensity(getTargetPixelDensity());
  videoLayer.clear();
  videoLayerReady = true;
  videoLayerCtx = videoLayer.drawingContext;
}

export function resetVideoFade() {
  videoFadeStart = null;
  lastVideoTime = -1;
  hasVideoFrame = false;
}

// ----------------------------------------------------
// GETTERS & ACCELERATORS
// ----------------------------------------------------
export function getVideoLayerCanvas() {
  return (videoLayerReady && videoLayerCtx) ? videoLayerCtx.canvas : null;
}

export function getVideoFadeAlpha() {
  if (!hasVideoFrame || videoFadeStart === null) return 0;
  const t = (awrWeb.millis() - videoFadeStart) / videoFadeDuration;
  const clamped = Math.min(Math.max(t, 0), 1);
  return (1 - Math.cos(clamped * Math.PI)) / 2;
}

// ----------------------------------------------------
// CORE FRAME RENDERING PIPELINE
// ----------------------------------------------------
export function updateVideoFrame() {
  if (!bgVideoEl || !videoReady || !videoSourceReady || !videoLayerReady) return false;
  if (bgVideoEl.readyState < 2 || bgVideoEl.paused || bgVideoEl.currentTime <= 0) return hasVideoFrame;
  if (!bgVideoEl.videoWidth || !bgVideoEl.videoHeight) return false;

  const currentTime = bgVideoEl.currentTime;
  const hasAdvanced = currentTime !== lastVideoTime;

  if (hasVideoFrame && !hasAdvanced) return true;

  // Set a clean 720p internal sampling size boundary ONLY for fast getImageData() pixel reads
  const sampleW = 1280;
  const sampleH = 720;

  if (videoSourceWidth !== sampleW || videoSourceHeight !== sampleH) {
    videoSourceCanvas.width = sampleW;
    videoSourceCanvas.height = sampleH;
    videoSourceWidth = sampleW;
    videoSourceHeight = sampleH;
  }

  const targetDpr = getTargetPixelDensity();
  if (
    videoLayer.width !== awrWeb.width ||
    videoLayer.height !== awrWeb.height ||
    videoLayer._pixelDensity !== targetDpr
  ) {
    videoLayer.resizeCanvas(awrWeb.width, awrWeb.height);
    videoLayer.pixelDensity(targetDpr);
    videoLayerCtx = videoLayer.drawingContext;
  }

  try {
    // 1. Downscale to 720p offscreen buffer strictly for fast pixel color sampling
    videoSourceCtx.drawImage(bgVideoEl, 0, 0, sampleW, sampleH);

    // 2. Draw raw 4K video directly onto the visual canvas layer at full native backing resolution
    const backingW = videoLayerCtx.canvas.width;
    const backingH = videoLayerCtx.canvas.height;

    videoLayerCtx.save();
    videoLayerCtx.setTransform(1, 0, 0, 1, 0, 0);
    videoLayerCtx.imageSmoothingEnabled = true;
    videoLayerCtx.imageSmoothingQuality = 'high';
    videoLayerCtx.clearRect(0, 0, backingW, backingH);
    videoLayerCtx.drawImage(bgVideoEl, 0, 0, backingW, backingH);
    videoLayerCtx.restore();

    lastVideoTime = currentTime;
    hasVideoFrame = true;

    if (videoFadeStart === null) {
      videoFadeStart = awrWeb.millis();
    }

    return true;
  } catch (err) {
    return hasVideoFrame;
  }
}

// ----------------------------------------------------
// HIGH-PERFORMANCE PIXEL COLOUR SAMPLERS
// ----------------------------------------------------
export function sampleVideoColumn(x) {
  if (!videoSourceReady || !hasVideoFrame) return null;
  try {
    const scaleX = (x / awrWeb.width) * videoSourceWidth;
    const px = Math.floor(Math.max(0, Math.min(scaleX, videoSourceWidth - 1)));

    return videoSourceCtx.getImageData(px, 0, 1, videoSourceHeight).data;
  } catch (err) {
    return null;
  }
}

export function sampleVideoColor(x, y) {
  if (!videoSourceReady || !hasVideoFrame) return null;
  try {
    const scaleX = (x / awrWeb.width) * videoSourceWidth;
    const scaleY = (y / awrWeb.height) * videoSourceHeight;
    const px = Math.floor(Math.max(0, Math.min(scaleX, videoSourceWidth - 1)));
    const py = Math.floor(Math.max(0, Math.min(scaleY, videoSourceHeight - 1)));

    const d = videoSourceCtx.getImageData(px, py, 1, 1).data;
    return [d, d, d];
  } catch (err) {
    return null;
  }
}

// ----------------------------------------------------
// DUAL-BUFFER MEMORY TRACKING CHANNELS
// ----------------------------------------------------
let currentMobileImg = null;
let nextMobileImg = null;
let blendStartMillis = null;

let currentMobileImg = null;
let nextMobileImg = null;
let blendStartMillis = null;
const BLEND_DURATION = 520;

export function stageNextMobileFrame(freshImage) {
  if (!currentMobileImg) {
    currentMobileImg = freshImage;
    return;
  }
  if (nextMobileImg) {
    currentMobileImg = nextMobileImg;
  }
  nextMobileImg = freshImage;
  blendStartMillis = awrWeb.millis();
}

function drawCroppedImage(img, alpha) {
  if (!img) return;

  awrWeb.push();
  awrWeb.imageMode(awrWeb.CENTER);
  awrWeb.drawingContext.globalAlpha = alpha / 255;

  let imgW = img.width > 10 ? img.width : 3840;
  let imgH = img.height > 10 ? img.height : 2160;

  let scaleX = awrWeb.width / imgW;
  let scaleY = awrWeb.height / imgH;
  let dominantScale = Math.max(scaleX, scaleY);

  let renderWidth = imgW * dominantScale;
  let renderHeight = imgH * dominantScale;

  awrWeb.image(
    img,
    awrWeb.width / 2,
    awrWeb.height / 2,
    renderWidth,
    renderHeight
  );
  awrWeb.pop();
}

export function drawBackgroundFallback() {
  if (typeof isMobile !== 'undefined' && !isMobile) {
    if (bgPosterImg) {
      awrWeb.push();
      awrWeb.imageMode(awrWeb.CENTER);

      let currentAlpha = awrWeb.drawingContext.globalAlpha * 255;
      let safeAlpha = Math.max(100, currentAlpha);
      awrWeb.drawingContext.globalAlpha = safeAlpha / 255;

      let imgW = bgPosterImg.width > 10 ? bgPosterImg.width : 3840;
      let imgH = bgPosterImg.height > 10 ? bgPosterImg.height : 2160;

      let scaleX = awrWeb.width / imgW;
      let scaleY = awrWeb.height / imgH;
      let dominantScale = Math.max(scaleX, scaleY);

      let renderWidth = imgW * dominantScale;
      let renderHeight = imgH * dominantScale;

      awrWeb.image(
        bgPosterImg,
        awrWeb.width / 2,
        awrWeb.height / 2,
        renderWidth,
        renderHeight
      );
      awrWeb.pop();
    }
    return;
  }

  if (!currentMobileImg) {
    if (bgPosterImg) currentMobileImg = bgPosterImg;
    else return;
  }

  if (nextMobileImg && blendStartMillis !== null) {
    let elapsed = awrWeb.millis() - blendStartMillis;
    let progress = awrWeb.constrain(elapsed / BLEND_DURATION, 0, 1);

    let sineProgress = (1 - Math.cos(progress * Math.PI)) / 2;

    let currentAlpha = awrWeb.constrain((1 - sineProgress) * 255, 0, 255);
    let nextAlpha = awrWeb.constrain(sineProgress * 255, 0, 255);

    drawCroppedImage(currentMobileImg, currentAlpha);
    drawCroppedImage(nextMobileImg, nextAlpha);

    if (progress >= 1) {
      currentMobileImg = nextMobileImg;
      nextMobileImg = null;
      blendStartMillis = null;
    }
  } else {
    drawCroppedImage(currentMobileImg, 255);
  }
}

export function drawVideo() {
  if (typeof isMobile !== 'undefined' && isMobile) {
    drawBackgroundFallback();
    return;
  }

  let frameAvailable = false;
  if (videoReady && videoLayerReady) {
    frameAvailable = updateVideoFrame();
  }

  let alpha = 0;
  if (frameAvailable && hasVideoFrame && videoFadeStart !== null) {
    const rawT = awrWeb.constrain((awrWeb.millis() - videoFadeStart) / videoFadeDuration, 0, 1);
    const easedT = (1 - Math.cos(rawT * Math.PI)) / 2;
    alpha = easedT * 255;
  }

  if (alpha < 255) {
    drawBackgroundFallback();
  }

  if (!frameAvailable || !hasVideoFrame || alpha <= 0) return;

  awrWeb.push();
  awrWeb.drawingContext.globalAlpha = alpha / 255;
  awrWeb.imageMode(awrWeb.CENTER);

  let vidW = bgVideoEl.videoWidth > 10 ? bgVideoEl.videoWidth : 3840;
  let vidH = bgVideoEl.videoHeight > 10 ? bgVideoEl.videoHeight : 2160;

  let scaleX = awrWeb.width / vidW;
  let scaleY = awrWeb.height / vidH;
  let dominantScale = Math.max(scaleX, scaleY);

  let renderWidth = vidW * dominantScale;
  let renderHeight = vidH * dominantScale;

  awrWeb.image(
    videoLayer,
    awrWeb.width / 2,
    awrWeb.height / 2,
    renderWidth,
    renderHeight
  );

  awrWeb.pop();
}
