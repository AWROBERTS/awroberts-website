// ui.js

// -----------------------------
// INTERNAL P5 INSTANCE
// -----------------------------
let awrWeb = null;

export function bindUIP5(p) {
  awrWeb = p;
}

// -----------------------------
// UI STATE
// -----------------------------
export let emailText = 'info@awroberts.co.uk';
let emailSize;
let isHoveringEmail = false;

let icons = {};
let socialLinks = [
  { imgKey: 'github', url: 'https://github.com/awroberts' },
  { imgKey: 'linkedin', url: 'https://www.linkedin.com/in/alexander-roberts-53563312b/' },
  { imgKey: 'bandcamp', url: 'https://chewvalleytapes.bandcamp.com/' },
  { imgKey: 'youtube', url: 'https://www.youtube.com/@ChewValleyTapes' }
];

let hoveringSocial = -1;
let glowColor =0;
let fadeStartTime;
let diag;

// Render vector SVGs via HTMLImageElement -> p5.Graphics (p5 2.x loadImage uses createImageBitmap which rejects SVG Blobs)
function loadSvgLogo(url, size = 128) {
  return new Promise((resolve) => {
    const img = new Image();
    img.crossOrigin = 'anonymous';
    img.onload = () => {
      const g = awrWeb.createGraphics(size, size);
      g.pixelDensity(1);
      g.clear();
      const natW = img.naturalWidth || size;
      const natH = img.naturalHeight || size;
      const scale = Math.min(size / natW, size / natH);
      const w = natW * scale;
      const h = natH * scale;
      g.drawingContext.drawImage(img, (size - w) / 2, (size - h) / 2, w, h);
      resolve(g);
    };
    img.onerror = () => resolve(null);
    img.src = url;
  });
}

// -----------------------------
// PRELOAD
// -----------------------------
export async function preloadUIAssets() {
  diag = await fetch('/deployment.json').then(r => r.json()).catch(() => null);

  [
    icons.github,
    icons.linkedin,
    icons.bandcamp,
    icons.youtube,
    icons['logo-kubernetes'],
    icons['logo-helm'],
    icons['logo-traefik'],
    icons['logo-hlsjs'],
    icons['logo-p5js'],
    icons['logo-cilium'],
    icons['logo-docker'],
    icons['logo-containerd'],
    icons['logo-gatewayapi'],
    icons['logo-flux'],
    icons['logo-coredns'],
    icons['logo-prometheus'],
    icons['logo-grafana'],
  ] = await Promise.all([
    awrWeb.loadImage('/assets/github.png'),
    awrWeb.loadImage('/assets/linkedin.png'),
    awrWeb.loadImage('/assets/bandcamp.png'),
    awrWeb.loadImage('/assets/youtube.png'),
    loadSvgLogo('/assets/logos/kubernetes.svg'),
    loadSvgLogo('/assets/logos/helm.svg'),
    loadSvgLogo('/assets/logos/traefik.svg'),
    loadSvgLogo('/assets/logos/hlsjs.svg'),
    loadSvgLogo('/assets/logos/p5js.svg'),
    loadSvgLogo('/assets/logos/cilium.svg'),
    loadSvgLogo('/assets/logos/docker.svg'),
    loadSvgLogo('/assets/logos/containerd.svg'),
    loadSvgLogo('/assets/logos/gatewayapi.svg'),
    loadSvgLogo('/assets/logos/flux.svg'),
    loadSvgLogo('/assets/logos/coredns.svg'),
    loadSvgLogo('/assets/logos/prometheus.svg'),
    loadSvgLogo('/assets/logos/grafana.svg'),
  ]);
}

// -----------------------------
// INIT
// -----------------------------
export function initUI() {
  emailSize = awrWeb.constrain(
    awrWeb.min(awrWeb.windowWidth, awrWeb.windowHeight) * 0.026,
    13,
    32
  );

  awrWeb.textFont('CURWENFONT');
  awrWeb.textSize(emailSize);
  awrWeb.textAlign(awrWeb.RIGHT, awrWeb.TOP);

  fadeStartTime = awrWeb.millis();
}

// -----------------------------
// HIT TEST HELPERS
// -----------------------------
export function getEmailHitRect() {
  const margin = 30;
  const x = awrWeb.width - margin;
  const y = awrWeb.height - margin - emailSize;

  awrWeb.textSize(emailSize);
  const textW = awrWeb.textWidth(emailText);

  const padLeft = emailSize * 0.6;
  const padRight = emailSize * 0.2;
  const padY = emailSize * 0.25;

  return {
    left: x - textW - padLeft,
    right: x + padRight,
    top: y - padY,
    bottom: y + emailSize + padY,
    x,
    y
  };
}

function pointInRect(px, py, rect) {
  return px >= rect.left && px <= rect.right && py >= rect.top && py <= rect.bottom;
}

function pointInBox(px, py, x, y, size) {
  return px >= x && px <= x + size && py >= y && py <= y + size;
}

// -----------------------------
// GLOW
// -----------------------------
function drawGlow(x, y, w, h, alpha) {
  awrWeb.push();
  awrWeb.noStroke();
  awrWeb.fill(glowColor[0], glowColor[1], glowColor[2], alpha * 0.6);
  awrWeb.drawingContext.filter = 'blur(12px)';
  awrWeb.rect(x, y, w, h, 6);
  awrWeb.pop();
}

// -----------------------------
// EMAIL
// -----------------------------
function drawEmail() {
  const hit = getEmailHitRect();

  isHoveringEmail =
    awrWeb.mouseX >= hit.left &&
    awrWeb.mouseX <= hit.right &&
    awrWeb.mouseY >= hit.top &&
    awrWeb.mouseY <= hit.bottom;

  if (isHoveringEmail) {
    drawGlow(hit.left, hit.top, hit.right - hit.left, hit.bottom - hit.top, 255);
    awrWeb.cursor(awrWeb.HAND);
  } else {
    drawGlow(hit.left, hit.top, hit.right - hit.left, hit.bottom - hit.top, 0);
  }

  awrWeb.textSize(isHoveringEmail ? emailSize * 1.05 : emailSize);
  awrWeb.fill(255);
  awrWeb.textAlign(awrWeb.RIGHT, awrWeb.TOP);
  awrWeb.text(emailText, hit.x, hit.y);
}

function openEmail() {
  window.location.href = 'mailto:info@awroberts.co.uk';
}

// -----------------------------
// SOCIAL ICONS
// -----------------------------
function getSocialIconMetrics() {
  const size = awrWeb.constrain(
    awrWeb.min(awrWeb.windowWidth, awrWeb.windowHeight) * 0.036,
    22,
    38
  );
  const margin = 30;
  const gap = 16;
  const xStart = margin;
  const yStart = awrWeb.height - margin - size;
  return { size, margin, gap, xStart, yStart };
}

function drawSocialIcons() {
  const { size, gap, xStart, yStart } = getSocialIconMetrics();

  hoveringSocial = -1;

  const fadeProgress = awrWeb.constrain((awrWeb.millis() - fadeStartTime) / 1000, 0, 1);
  const alpha = fadeProgress * 255;

  socialLinks.forEach((item, i) => {
    const x = xStart + i * (size + gap);
    const y = yStart;

    const icon = icons[item.imgKey];

    const isHover =
      awrWeb.mouseX > x &&
      awrWeb.mouseX < x + size &&
      awrWeb.mouseY > y &&
      awrWeb.mouseY < y + size;

    if (isHover) {
      hoveringSocial = i;
      awrWeb.cursor(awrWeb.HAND);
    }

    const glowAlpha = isHover ? 255 : 0;
    const glowPad = 8;

    drawGlow(
      x - glowPad,
      y - glowPad,
      size + glowPad * 2,
      size + glowPad * 2,
      glowAlpha
    );

    if (icon && icon.width > 0 && icon.height > 0) {
      awrWeb.push();
      awrWeb.drawingContext.globalAlpha = alpha / 255;
      awrWeb.image(icon, x, y, size, size);
      awrWeb.pop();
    }
  });
}

function openSocial(index) {
  if (index < 0 || index >= socialLinks.length) return;
  window.open(socialLinks[index].url, '_blank', 'noopener,noreferrer');
}

// -----------------------------
// DEPLOYMENT INFO
// -----------------------------
function drawDeploymentInfo() {
  if (!diag) return;

  const baseSize = awrWeb.min(awrWeb.windowWidth, awrWeb.windowHeight) * 0.018;
  const rowHeight = baseSize * 1.3;
  const margin = 30;
  const boxSize = baseSize;

  // ====================================================
  // 1. BOTTOM RIGHT: PACKAGES WITH LEFT-ALIGNED LOGOS
  // ====================================================
  const softwareEntries = [
    { logoKey: 'logo-containerd', value: diag.containerd?.version ?? 'N/A' },
    { logoKey: 'logo-docker',     value: diag.docker?.version ?? 'N/A' },
    { logoKey: 'logo-cilium',     value: diag.cilium?.version ?? 'N/A' },
    { logoKey: 'logo-kubernetes', value: diag.kubernetes?.version ?? 'N/A' },
    { logoKey: 'logo-gatewayapi', value: diag.gatewayAPI?.version ?? 'N/A' },
    { logoKey: 'logo-helm',       value: diag.helm?.version ?? 'N/A' },
    { logoKey: 'logo-traefik',    value: diag.traefik?.build?.version ?? 'N/A' },
    { logoKey: 'logo-flux',       value: diag.flux?.version ?? 'N/A' },
    { logoKey: 'logo-coredns',    value: diag.coredns?.version ?? 'N/A' },
    { logoKey: 'logo-prometheus', value: diag.prometheus?.version ?? 'N/A' },
    { logoKey: 'logo-grafana',    value: diag.grafana?.version ?? 'N/A' },
    { logoKey: 'logo-hlsjs',      value: diag.libraries?.['hls.js']?.version ?? 'N/A' },
    { logoKey: 'logo-p5js',       value: diag.libraries?.['p5.js']?.version ?? 'N/A' }
  ];

  awrWeb.textSize(baseSize);
  awrWeb.fill(255);
  awrWeb.textAlign(awrWeb.LEFT, awrWeb.CENTER);

  const logoTextGap = boxSize * 0.45;
  const itemGap = boxSize * 1.35;
  const maxTopWidth = awrWeb.width - margin * 2;
  let curX = margin;
  let curY = margin;

  for (const { logoKey, value } of softwareEntries) {
    const textW = awrWeb.textWidth(value);
    const itemW = boxSize + logoTextGap + textW;
    if (curX > margin && curX + itemW > margin + maxTopWidth) {
      curX = margin;
      curY += rowHeight * 1.15;
    }
    const rowMidpointY = curY + (rowHeight / 2);
    if (logoKey) {
      const img = icons[logoKey];
      if (img && img.width > 0) {
        const scale = Math.min(boxSize / img.width, boxSize / img.height);
        const w = img.width * scale;
        const h = img.height * scale;
        awrWeb.push();
        awrWeb.image(img, curX + (boxSize - w) / 2, rowMidpointY - (h / 2), w, h);
        awrWeb.pop();
      }
    }
    awrWeb.text(value, curX + boxSize + logoTextGap, rowMidpointY);
    curX += itemW + itemGap;
  }

  const clusterTopology = [
    { target: 'Cluster Load-Balancer', value: diag.awroberts?.service?.clusterIP ?? 'N/A', extra: 'Traefik Ingress Routing' },
    { target: 'Node: awr [amd64]',     value: diag.pods?.web?.ip ?? 'N/A',               extra: 'awroberts-web-pod' },
    { target: 'Node: awr-ffmpeg [arm64]', value: diag.pods?.backgroundFfmpeg?.ip ?? 'N/A',  extra: 'background-ffmpeg-worker' },
  ];

  awrWeb.textAlign(awrWeb.LEFT, awrWeb.TOP);
  const { size: socialSize } = getSocialIconMetrics();
  const leftX = margin;
  let leftY = awrWeb.height - margin - socialSize - 22 - (rowHeight * clusterTopology.length * 1.5);

  for (const { target, value, extra } of clusterTopology) {
    awrWeb.fill(255);
    awrWeb.text(target, leftX, leftY);
    awrWeb.text(`    IP: ${value}    ${extra}`, leftX, leftY + (baseSize * 1.1));

    leftY += rowHeight * 1.6;
  }
}

// -----------------------------
// POINTER HANDLING
// -----------------------------
export function handlePointerActivation(px, py) {
  const emailHit = getEmailHitRect();
  if (pointInRect(px, py, emailHit)) {
    openEmail();
    return true;
  }

  const { size, gap, xStart, yStart } = getSocialIconMetrics();

  for (let i = 0; i < socialLinks.length; i++) {
    const x = xStart + i * (size + gap);
    const y = yStart;

    if (pointInBox(px, py, x, y, size)) {
      openSocial(i);
      return true;
    }
  }

  return false;
}

// -----------------------------
// RESIZE
// -----------------------------
export function handleResize() {
  if (emailSize) {
    emailSize = awrWeb.constrain(
      awrWeb.min(awrWeb.windowWidth, awrWeb.windowHeight) * 0.05,
      16,
      70
    );
    awrWeb.textSize(emailSize);
  }
}

// -----------------------------
// DRAW UI WRAPPER
// -----------------------------
export function drawUI() {
  drawEmail();
  drawSocialIcons();
  drawDeploymentInfo();
}
