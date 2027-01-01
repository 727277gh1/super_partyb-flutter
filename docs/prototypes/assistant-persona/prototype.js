const STATES = [
  {
    key: "unavailable",
    name: "不可用",
    desc: "麦克风未开启 / 权限被拒绝",
    status: "麦克风未开启",
    hint: "请检查麦克风权限，或改用文字模式",
    tone: "muted",
    eyes: "closed",
    mouth: "flat",
    ring: "dashed",
    anim: "none",
    body: "none",
    actions: ["去设置", "改用文字"],
  },
  {
    key: "idle",
    name: "空闲",
    desc: "有语音端点，等待开始",
    status: "准备好了",
    hint: "点麦克风开始，或直接说话",
    tone: "brand",
    eyes: "open",
    mouth: "smile",
    ring: "soft",
    anim: "none",
    body: "breathe",
  },
  {
    key: "connecting",
    name: "开麦中",
    desc: "启动采集 / 声纹录入",
    status: "开麦中…",
    hint: "正在准备麦克风",
    tone: "brand",
    eyes: "open",
    mouth: "line",
    ring: "closing",
    anim: "none",
    body: "pulse",
  },
  {
    key: "listening",
    name: "倾听",
    desc: "真实 inputLevel 驱动",
    status: "正在听",
    hint: "说完停一下，先核对草稿",
    tone: "brand",
    eyes: "wide",
    mouth: "smile",
    ring: "level",
    anim: "none",
    body: "breathe",
  },
  {
    key: "transcribing",
    name: "识别中",
    desc: "语音转文字",
    status: "正在识别语音",
    hint: "转写中，可取消本句",
    tone: "brand",
    eyes: "up",
    mouth: "line",
    ring: "soft",
    anim: "scan",
    body: "float",
    scan: true,
  },
  {
    key: "understanding",
    name: "理解中",
    desc: "解析 / 改写 / 决策",
    status: "正在理解",
    hint: "正在整理你的意思",
    tone: "brand",
    eyes: "side",
    mouth: "line",
    ring: "soft",
    anim: "none",
    body: "sway",
  },
  {
    key: "awaitingUser",
    name: "待确认",
    desc: "需要确认 / 选择 / 重说",
    status: "需要你确认",
    hint: "确认后才会继续",
    tone: "warm",
    eyes: "open",
    mouth: "flat",
    ring: "warm",
    anim: "none",
    body: "nudge",
    confirm: true,
  },
  {
    key: "sending",
    name: "发送中",
    desc: "提交请求在途",
    status: "发送中…",
    hint: "正在提交消息",
    tone: "brand",
    eyes: "up",
    mouth: "line",
    ring: "soft",
    anim: "none",
    body: "lift",
  },
  {
    key: "waiting",
    name: "等待回复",
    desc: "已提交，等待首个事件",
    status: "等待回复",
    hint: "已提交，等待服务端处理",
    tone: "brand",
    eyes: "up",
    mouth: "line",
    ring: "soft",
    anim: "none",
    body: "breathe",
  },
  {
    key: "thinking",
    name: "思考中",
    desc: "Agent 思考，无运行步骤",
    status: "正在思考",
    hint: "已运行 6 秒",
    tone: "brand",
    eyes: "up",
    mouth: "line",
    ring: "soft",
    anim: "none",
    body: "think",
  },
  {
    key: "tooling",
    name: "执行工具",
    desc: "有 running step",
    status: "正在查看文件",
    hint: "步骤 2/4 · 正在执行",
    tone: "brand",
    eyes: "side",
    mouth: "line",
    ring: "orbit",
    ringTone: "warm",
    anim: "orbit",
    body: "work",
    orbit: true,
    activeOrbit: 1,
  },
  {
    key: "replying",
    name: "回复中",
    desc: "正文流式增长",
    status: "正在回复",
    hint: "仍在生成回复…",
    tone: "brand",
    eyes: "happy",
    mouth: "smile",
    ring: "soft",
    anim: "flow",
    body: "float",
    preview: "我会先核对这周的交付物，再把需要确认的两项列出来。",
  },
  {
    key: "preparingSpeech",
    name: "准备语音",
    desc: "正文完成，TTS 准备中",
    status: "正在准备语音",
    hint: "文字回复已完成",
    tone: "brand",
    eyes: "open",
    mouth: "o",
    ring: "soft",
    anim: "none",
    body: "pulse",
    preview: "我会先核对这周的交付物，再把需要确认的两项列出来。",
  },
  {
    key: "speaking",
    name: "播报中",
    desc: "音频播放中",
    status: "正在回答",
    hint: "说「停」可打断，或点跳过",
    tone: "brand",
    eyes: "happy",
    mouth: "o",
    ring: "wave",
    anim: "wave",
    body: "wave",
    preview: "我会先核对这周的交付物，再把需要确认的两项列出来。",
  },
  {
    key: "paused",
    name: "已暂停",
    desc: "暂停监听 / 空闲超时",
    status: "已暂停",
    hint: "草稿已保留",
    tone: "muted",
    eyes: "closed",
    mouth: "flat",
    ring: "soft",
    anim: "none",
    body: "none",
    actions: ["继续监听", "丢弃草稿"],
  },
  {
    key: "error",
    name: "出错",
    desc: "转写 / 发送 / 回复 / 超时失败",
    status: "转写失败",
    hint: "可以重试、重说这一句或跳过",
    tone: "error",
    eyes: "sad",
    mouth: "flat",
    ring: "error",
    anim: "none",
    body: "none",
    actions: ["重试", "重说这一句", "跳过"],
  },
];

const MODIFIERS = {
  "": "",
  muted: "已关麦",
  needsConfirmation: "需要确认",
  needsChoice: "需要选择",
  historyReview: "回看历史",
  partialTts: "语音部分可用",
  turnCompleted: "本轮已完成",
};

const stateByKey = Object.fromEntries(STATES.map((state) => [state.key, state]));
let currentStateKey = "listening";

const $ = (selector) => document.querySelector(selector);

function escapeHtml(value) {
  return String(value)
    .replaceAll("&", "&amp;")
    .replaceAll("<", "&lt;")
    .replaceAll(">", "&gt;")
    .replaceAll('"', "&quot;");
}

function eyesMarkup(kind) {
  const open = (x, y, w, h) =>
    `<rect class="eye" x="${x}" y="${y}" width="${w}" height="${h}" rx="${w / 2}" />`;
  let inner;
  switch (kind) {
    case "closed":
      inner = `<path class="eye-line" d="M 39 49 Q 44 53 49 49" />
        <path class="eye-line" d="M 71 49 Q 76 53 81 49" />`;
      break;
    case "wide":
      inner = open(38, 39, 11, 17) + open(71, 39, 11, 17);
      break;
    case "up":
      inner = open(40, 38, 9, 14) + open(71, 38, 9, 14);
      break;
    case "side":
      inner = open(44, 42, 9, 14) + open(75, 42, 9, 14);
      break;
    case "happy":
      inner = `<path class="eye-line" d="M 38 50 Q 44 42 50 50" />
        <path class="eye-line" d="M 70 50 Q 76 42 82 50" />`;
      break;
    case "sad":
      inner = `<path class="eye-line" d="M 39 46 L 49 51" />
        <path class="eye-line" d="M 71 51 L 81 46" />`;
      break;
    case "open":
    default:
      inner = open(40, 42, 9, 14) + open(71, 42, 9, 14);
      break;
  }
  return `<g class="mascot-eyes eyes-${kind}">${inner}</g>`;
}

function mouthMarkup(kind) {
  let inner;
  switch (kind) {
    case "smile":
      inner = `<path class="mouth" d="M 54 62 Q 60 67 66 62" />`;
      break;
    case "o":
      inner = `<path class="mouth" d="M 57 64 C 57 60.5 63 60.5 63 64 C 63 67.5 57 67.5 57 64 Z" />`;
      break;
    case "line":
      inner = `<path class="mouth" d="M 55 63 L 65 63" />`;
      break;
    case "flat":
    default:
      inner = `<path class="mouth" d="M 56 63 L 64 63" />`;
      break;
  }
  return `<g class="mascot-mouth mouth-${kind}">${inner}</g>`;
}

const RING = { cx: 60, cy: 64, rx: 56, ry: 24, rotation: 18 };

function ellipsePoint(angle) {
  const rad = (angle * Math.PI) / 180;
  const rot = (RING.rotation * Math.PI) / 180;
  const cosA = Math.cos(rad);
  const sinA = Math.sin(rad);
  const cosR = Math.cos(rot);
  const sinR = Math.sin(rot);
  return [
    RING.cx + RING.rx * cosA * cosR - RING.ry * sinA * sinR,
    RING.cy + RING.rx * cosA * sinR + RING.ry * sinA * cosR,
  ];
}

function ellipseArcPath(startAngle, endAngle, largeArc = 0) {
  const [sx, sy] = ellipsePoint(startAngle);
  const [ex, ey] = ellipsePoint(endAngle);
  const sweep = endAngle >= startAngle ? 1 : 0;
  return `M ${sx.toFixed(1)} ${sy.toFixed(1)} A ${RING.rx} ${RING.ry} ${RING.rotation} ${largeArc} ${sweep} ${ex.toFixed(1)} ${ey.toFixed(1)}`;
}

const TOKEN_SPECS = {
  // 输入球：从星环背面右侧沿环进入 Agent，避开前景工具节点。
  inbound: { start: 320, end: 372, duration: 1.6 },
};
// 思考球 / 工具球：从 Agent 沿前景弧向左侧排队，与回复数据流同向。
// 先出现的小球走得更远，后来者依次落后 20°。
const FRONT_TOKEN_START = 70;
const FRONT_TOKEN_TARGET = 118;
const FRONT_TOKEN_STEP = 20;

function tokenSpec(kind, index = 0) {
  if (kind === "inbound") return TOKEN_SPECS.inbound;
  if (kind !== "thinking" && kind !== "tooling") return null;
  return {
    start: FRONT_TOKEN_START,
    end: FRONT_TOKEN_TARGET - index * FRONT_TOKEN_STEP,
    duration: 1.4,
  };
}
const TOKEN_ORDER = ["inbound", "thinking", "tooling"];
const STATE_TOKEN_KIND = {
  transcribing: "inbound",
  understanding: "inbound",
  sending: "inbound",
  waiting: "thinking",
  thinking: "thinking",
  tooling: "tooling",
};
let activityTokens = [];
let demoTimers = [];

function syncActivityTokens(stateKey) {
  const kind = STATE_TOKEN_KIND[stateKey];
  if (!kind) {
    activityTokens = [];
    return;
  }
  if (kind === "inbound") {
    // 输入球是瞬态：新的客户端输入开始时，旧的思考/工具队列作废。
    activityTokens = activityTokens.filter((token) => token.kind === "inbound");
  } else {
    // 进入思考/工具时输入球已被 Agent 吸收，只累积思考与工具球。
    activityTokens = activityTokens.filter((token) => token.kind !== "inbound");
  }
  if (!activityTokens.some((token) => token.kind === kind)) {
    activityTokens.push({ kind, startedAt: performance.now() });
    activityTokens.sort(
      (a, b) => TOKEN_ORDER.indexOf(a.kind) - TOKEN_ORDER.indexOf(b.kind),
    );
  }
}

function previewTokensForState(state) {
  const kind = STATE_TOKEN_KIND[state.key];
  return kind ? [{ kind, progress: 0.62, preview: true }] : [];
}

function ringDetail(state) {
  switch (state.key) {
    case "tooling":
      return {
        nodes: [
          { angle: 75, kind: "filled", check: true, radius: 9, anim: "activate" },
          { angle: 100, kind: "filled", active: true, radius: 9, anim: "activate" },
          { angle: 125, kind: "hollow", radius: 7.5 },
          { angle: 150, kind: "hollow", radius: 7.5 },
        ],
      };
    case "replying":
    case "speaking":
      return { flow: "active" };
    case "preparingSpeech":
      return { flow: "paused" };
    default:
      return {};
  }
}

function tokenPosition(kind, progress, index = 0) {
  const spec = tokenSpec(kind, index);
  if (!spec) return [0, 0];
  const angle = spec.start + (spec.end - spec.start) * progress;
  return ellipsePoint(angle);
}

function tokenMarkup(token, options = {}, index = 0) {
  const spec = tokenSpec(token.kind, index);
  if (!spec) return "";
  const circles = `<circle class="ring-token-halo ${token.kind}" r="14" />
      <circle class="ring-token-surface" r="10.4" />
      <circle class="ring-token ${token.kind}" r="8.2" />`;
  const reduceMotion = document.body.classList.contains("reduce-motion");
  const preview = options.preview === true || token.preview === true || reduceMotion;
  if (preview) {
    const progress = token.progress ?? 0.62;
    const [x, y] = tokenPosition(token.kind, progress, index);
    return `<g class="ring-token-group" transform="translate(${x.toFixed(1)} ${y.toFixed(1)})">${circles}</g>`;
  }
  const elapsed = Math.max(
    0,
    (performance.now() - (token.startedAt ?? performance.now())) / 1000,
  );
  const begin = -Math.min(elapsed, spec.duration);
  const path = ellipseArcPath(spec.start, spec.end);
  return `<g class="ring-token-group">
    <animateMotion path="${path}" dur="${spec.duration}s" begin="${begin.toFixed(2)}s" fill="freeze" />
    ${circles}
  </g>`;
}

function ringTokensMarkup(tokens = [], options = {}) {
  return tokens.map((token, index) => tokenMarkup(token, options, index)).join("");
}

function ringGlyphMarkup(state, options = {}) {
  const kind = options.turnCompleted
    ? "check"
    : state.key === "awaitingUser"
      ? "question"
      : state.key === "error"
        ? "alert"
        : "";
  if (!kind) return "";
  const [x, y] = ellipsePoint(210);
  const r = 16;
  if (kind === "check") {
    return `<g class="ring-glyph">
      <circle class="ring-glyph-bg" cx="${x.toFixed(1)}" cy="${y.toFixed(1)}" r="${r}" />
      <path class="ring-glyph-check" d="M ${(x - 7.5).toFixed(1)} ${y.toFixed(1)} L ${(x - 2.7).toFixed(1)} ${(y + 5.5).toFixed(1)} L ${(x + 8).toFixed(1)} ${(y - 6.5).toFixed(1)}" />
    </g>`;
  }
  const text = kind === "question" ? "?" : "!";
  return `<g class="ring-glyph">
    <circle class="ring-glyph-bg" cx="${x.toFixed(1)}" cy="${y.toFixed(1)}" r="${r}" />
    <text class="ring-glyph-text" x="${x.toFixed(1)}" y="${(y + 7.5).toFixed(1)}" text-anchor="middle">${text}</text>
  </g>`;
}

function ringNodeMarkup(node, index) {
  const [x, y] = ellipsePoint(node.angle);
  const classes = ["ring-node", node.kind || "hollow"];
  if (node.active) classes.push("active");
  if (node.check) classes.push("completed");
  if (node.anim) classes.push(`node-${node.anim}`);
  const radius = node.radius ?? (node.kind === "filled" ? (node.active ? 8.5 : 8) : 7);
  const halo = node.active
    ? `<circle class="ring-node-halo" cx="${x.toFixed(1)}" cy="${y.toFixed(1)}" r="${(radius + 6).toFixed(1)}" />`
    : "";
  const check = node.check
    ? `<path class="ring-node-check" d="M ${(x - 4).toFixed(1)} ${(y + 0.2).toFixed(1)} L ${(x - 1).toFixed(1)} ${(y + 3.2).toFixed(1)} L ${(x + 4.2).toFixed(1)} ${(y - 3).toFixed(1)}" />`
    : "";
  return `${halo}<circle class="${classes.join(" ")}" cx="${x.toFixed(1)}" cy="${y.toFixed(1)}" r="${radius}" style="--node-index:${index}" />${check}`;
}

const RING_BASE_STYLE = { opacity: 0.52, width: 3.6 };

function ringBackMarkup() {
  return `<ellipse class="ring" cx="${RING.cx}" cy="${RING.cy}" rx="${RING.rx}" ry="${RING.ry}" transform="rotate(${RING.rotation} ${RING.cx} ${RING.cy})" opacity="${RING_BASE_STYLE.opacity}" stroke-width="${RING_BASE_STYLE.width}" />`;
}

function ringOverlayMarkup(state) {
  const frontPath = ellipseArcPath(0, 180);
  if (state.key === "unavailable") {
    return `<ellipse class="ring-overlay-dash" cx="${RING.cx}" cy="${RING.cy}" rx="${RING.rx}" ry="${RING.ry}" transform="rotate(${RING.rotation} ${RING.cx} ${RING.cy})" />`;
  }
  if (state.key === "listening") {
    return `<path class="ring-overlay-glow" d="${frontPath}" />`;
  }
  if (state.key === "awaitingUser") {
    return `<path class="ring-overlay-accent warm" d="${frontPath}" />`;
  }
  if (state.key === "error") {
    return `<path class="ring-overlay-accent error" d="${frontPath}" />`;
  }
  return "";
}

function ringFrontMarkup(state, options = {}) {
  if (options.detailed === false) return "";
  const front = `<path class="ring ring-front" d="${ellipseArcPath(0, 180)}" opacity="${RING_BASE_STYLE.opacity}" stroke-width="${RING_BASE_STYLE.width}" />`;
  const overlay = ringOverlayMarkup(state);
  const detail = ringDetail(state);
  const flow = detail.flow
    ? `<path class="ring-flow${detail.flow === "paused" ? " paused" : ""}" d="${ellipseArcPath(45, 180)}" />`
    : "";
  const nodes = (detail.nodes || []).map(ringNodeMarkup).join("");
  const tokens = ringTokensMarkup(options.tokens || [], { preview: options.preview });
  const glyph = ringGlyphMarkup(state, options);
  return `${front}${overlay}${flow}${nodes}${tokens}${glyph}`;
}

function completionBadgeMarkup() {
  return `<g class="ring-glyph">
    <circle class="ring-glyph-bg" cx="21" cy="21" r="13" />
    <path class="ring-glyph-check" d="M 15 21 L 19.5 25.5 L 27 16.5" />
  </g>`;
}

function badgeMarkup(state, size, options = {}) {
  const showAgent = size >= 64;
  const agent = showAgent
    ? `<g>
        <circle class="agent-badge-bg" cx="98" cy="95" r="13" />
        <text class="agent-badge-text" x="98" y="100" text-anchor="middle">P</text>
      </g>`
    : "";
  const completion = options.turnCompleted ? completionBadgeMarkup() : "";
  return `<circle class="badge-bg" cx="60" cy="60" r="52" />
    <g transform="translate(16.8 16.8) scale(0.72)">
      <path class="bubble badge-bubble" d="M 60 12 C 84 12 102 29 102 52 C 102 75 84 91 62 91 C 54 91 47 88 41 83 L 24 94 C 20 97 14 93 16 88 L 22 73 C 17 67 14 60 14 52 C 14 29 36 12 60 12 Z" />
      <rect class="eye badge-eye" x="39" y="45" width="9" height="13" rx="4.5" />
      <rect class="eye badge-eye" x="72" y="45" width="9" height="13" rx="4.5" />
    </g>
    ${agent}
    ${completion}`;
}

function mascotSvg(state, size, options = {}) {
  const variant = options.variant || (size <= 36 ? "badge" : size <= 48 ? "simple" : "full");
  if (variant === "badge") {
    return `<svg class="mascot-svg" width="${size}" height="${size}" viewBox="0 0 120 120" role="img" aria-label="${escapeHtml(state.name)}">
      ${badgeMarkup(state, size, options)}
    </svg>`;
  }
  const simple = variant === "simple";
  const bodyTransform =
    state.key === "paused"
      ? "translate(0 2)"
      : state.key === "listening"
        ? "translate(60 60) scale(1.02) translate(-60 -60)"
        : state.key === "thinking"
          ? "translate(60 60) rotate(-2) translate(-60 -60)"
          : state.key === "speaking"
            ? "translate(60 60) rotate(1.5) translate(-60 -60)"
            : "";
  const showAgent = size >= 64 && options.showAgent !== false;
  const agent = showAgent
    ? `<g>
        <circle class="agent-badge-bg" cx="98" cy="95" r="13" />
        <text class="agent-badge-text" x="98" y="100" text-anchor="middle">P</text>
      </g>`
    : "";
  const completion = options.turnCompleted && simple ? completionBadgeMarkup() : "";
  const scan = state.scan
    ? `<line class="scan-line" x1="43" y1="62" x2="77" y2="62" />`
    : "";
  return `<svg class="mascot-svg" width="${size}" height="${size}" viewBox="0 0 120 120" role="img" aria-label="${escapeHtml(state.name)}">
    ${ringBackMarkup()}
    <g transform="${bodyTransform}">
      <g class="mascot-body">
        <path class="bubble" d="M 60 12 C 84 12 102 29 102 52 C 102 75 84 91 62 91 C 54 91 47 88 41 83 L 24 94 C 20 97 14 93 16 88 L 22 73 C 17 67 14 60 14 52 C 14 29 36 12 60 12 Z" />
        <path class="bubble-highlight" d="M 35 27 C 43 20 53 17 63 18 C 52 21 43 27 38 36 C 35 35 33 31 35 27 Z" />
        ${eyesMarkup(state.eyes)}
        ${simple ? "" : mouthMarkup(state.mouth)}
        ${scan}
      </g>
    </g>
    ${ringFrontMarkup(state, { detailed: !simple, turnCompleted: options.turnCompleted, tokens: options.tokens || [], preview: options.preview === true })}
    ${agent}
    ${completion}
  </svg>`;
}

function mascotHtml(state, size, options = {}) {
  const variant = options.variant || (size <= 36 ? "badge" : size <= 48 ? "simple" : "full");
  const anim = state.anim && state.anim !== "none" ? ` anim-${state.anim}` : "";
  const bodyAnim = ` body-${state.body || "none"}`;
  const halo = options.halo === false ? "" : `<span class="mascot-halo" aria-hidden="true"></span>`;
  const compact = size < 64 ? " compact" : "";
  const ringTone = state.ringTone ? ` ring-tone-${state.ringTone}` : "";
  const wrapClass = `mascot-wrap tone-${state.tone}${ringTone}${compact}${bodyAnim}${anim}`;
  const style = `width:${size}px;height:${size}px`;
  return `<div class="${wrapClass}" style="${style}">
    ${halo}
    ${mascotSvg(state, size, { ...options, variant })}
  </div>`;
}

function renderHero(state, modifierKey) {
  const turnCompleted = modifierKey === "turnCompleted";
  $("#hero-mascot").innerHTML = mascotHtml(state, 220, { variant: "full", showAgent: true, turnCompleted, tokens: activityTokens });
  $("#hero-caption-title").textContent = state.status;
  $("#hero-caption-sub").textContent = state.hint;
  $("#hero-state-meta").innerHTML = `
    <span class="pill accent">${escapeHtml(state.key)}</span>
    <span class="pill">${escapeHtml(state.desc)}</span>
    <span class="pill ${state.tone === "warm" ? "warm" : state.tone === "error" ? "error" : ""}">${escapeHtml(state.hint)}</span>
    ${turnCompleted ? `<span class="pill accent">turnCompleted · 本轮已完成</span>` : ""}
    <span class="pill">累积队列：${activityTokens.length ? activityTokens.map((token) => token.kind).join(" → ") : "空"}</span>
  `;
  const select = $("#hero-state");
  if (select.value !== state.key) select.value = state.key;
}

function renderSizes(state, modifierKey) {
  const turnCompleted = modifierKey === "turnCompleted";
  const tiers = [
    { size: 36, title: "36dp", desc: "顶栏 / 列表 · 角色徽章", variant: "badge", halo: false },
    { size: 48, title: "48dp", desc: "展开态 · 简化气泡", variant: "simple", halo: false },
    { size: 64, title: "64dp", desc: "横屏 / 紧凑 · 完整团子", variant: "full", halo: true },
    { size: 72, title: "72dp", desc: "有正文预览 · 降一档", variant: "full", halo: true },
    { size: 96, title: "96dp", desc: "通话主区 · 主要表演", variant: "full", halo: true },
  ];
  $("#size-row").innerHTML = tiers
    .map(
      (tier) => `<div class="size-card">
        <div class="size-canvas">${mascotHtml(state, tier.size, { variant: tier.variant, halo: tier.halo, showAgent: tier.size >= 64, turnCompleted, tokens: activityTokens })}</div>
        <strong>${tier.title}</strong>
        <span>${escapeHtml(tier.desc)}</span>
      </div>`,
    )
    .join("");
}

function renderGallery(state) {
  $("#state-grid").innerHTML = STATES.map(
    (item) => `<button class="state-card" type="button" data-state="${item.key}" aria-pressed="${item.key === state.key}">
      ${mascotHtml(item, 64, { variant: "full", halo: false, showAgent: true, tokens: previewTokensForState(item), preview: true })}
      <span class="state-card-copy">
        <strong>${escapeHtml(item.name)}</strong>
        <code>${escapeHtml(item.key)}</code>
        <span>${escapeHtml(item.desc)}</span>
      </span>
    </button>`,
  ).join("");
  document.querySelectorAll(".state-card").forEach((button) => {
    button.addEventListener("click", () => setState(button.dataset.state));
  });
}

function renderPhone(state, modifierKey) {
  const modifier = MODIFIERS[modifierKey] || "";
  const modifierClass =
    modifierKey === "needsConfirmation" || modifierKey === "needsChoice"
      ? "warm"
      : modifierKey === "muted" || modifierKey === "partialTts"
        ? ""
        : "";
  const avatarSize = state.preview ? 72 : 96;
  const modifierPills = modifier
    ? `<span class="pill ${modifierClass}">${escapeHtml(modifier)}</span>`
    : "";
  const turnCompleted = modifierKey === "turnCompleted";
  let card = "";
  if (state.confirm || modifierKey === "needsConfirmation") {
    card = `<div class="phone-card warm">
      <strong>需要你确认</strong>
      <p>确认发送这条消息？发送后才会进入服务端处理。</p>
      <div class="phone-card-actions">
        <button class="phone-chip-button primary" type="button">确认发送</button>
        <button class="phone-chip-button" type="button">取消</button>
      </div>
    </div>`;
  } else if (modifierKey === "needsChoice") {
    card = `<div class="phone-card warm">
      <strong>需要选择</strong>
      <p>你想打开哪一个交付物？</p>
      <div class="phone-card-actions">
        <button class="phone-chip-button primary" type="button">周报.pdf</button>
        <button class="phone-chip-button" type="button">预览图.png</button>
      </div>
    </div>`;
  } else if (state.key === "error") {
    card = `<div class="phone-card error">
      <strong>转写失败</strong>
      <p>${escapeHtml(state.hint)}</p>
      <div class="phone-card-actions">
        <button class="phone-chip-button primary" type="button">重试</button>
        <button class="phone-chip-button" type="button">重说这一句</button>
        <button class="phone-chip-button" type="button">跳过</button>
      </div>
    </div>`;
  } else if (state.actions?.length) {
    card = `<div class="phone-card">
      <strong>${escapeHtml(state.name)}</strong>
      <p>${escapeHtml(state.hint)}</p>
      <div class="phone-card-actions">
        ${state.actions.map((action, index) => `<button class="phone-chip-button${index === 0 ? " primary" : ""}" type="button">${escapeHtml(action)}</button>`).join("")}
      </div>
    </div>`;
  } else if (state.preview) {
    card = `<div class="phone-reply">
      <strong>助手回复</strong>
      ${escapeHtml(state.preview)}
    </div>`;
  } else if (modifierKey === "partialTts") {
    card = `<div class="phone-card">
      <strong>语音部分可用</strong>
      <p>已播报前 2 段，剩余文字已保留，可重播或继续阅读。</p>
    </div>`;
  } else if (turnCompleted) {
    card = `<div class="phone-card">
      <strong>本轮已完成</strong>
      <p>左上角出现对勾徽记；开始下一轮或重新监听时清除。</p>
    </div>`;
  }

  const interrupt =
    state.key === "speaking"
      ? `<div class="phone-interrupt"><span class="phone-wave" aria-hidden="true"><i></i><i></i><i></i><i></i></span><span>说「停」可打断，或点跳过</span></div>`
      : state.key === "listening"
        ? `<div class="phone-interrupt"><span class="phone-wave" aria-hidden="true"><i></i><i></i><i></i><i></i></span><span>${escapeHtml(state.hint)}</span></div>`
        : "";

  $("#phone-screen").innerHTML = `
    <div class="phone-header">
      <div class="phone-title">
        <strong>成蹊 · 产品助手</strong>
        <span>语音模式 · 当前助手 P</span>
      </div>
      <button class="phone-icon-button primary" type="button" aria-label="切换到文字模式">文字</button>
      <button class="phone-icon-button" type="button" aria-label="更多">⋯</button>
      <button class="phone-icon-button" type="button" aria-label="关闭">✕</button>
    </div>
    <div class="phone-main">
      <div class="phone-avatar">
        ${mascotHtml(state, avatarSize, { variant: "full", showAgent: true, halo: true, turnCompleted, tokens: activityTokens })}
      </div>
      <p class="phone-status${state.key === "error" ? " error" : ""}">${escapeHtml(state.status)}</p>
      <p class="phone-hint">${escapeHtml(state.hint)}</p>
      <div class="phone-modifier-row">${modifierPills}</div>
      ${card}
      <span class="phone-details-toggle">查看对话详情</span>
    </div>
    <div class="phone-dock">
      ${interrupt}
      <div class="phone-dock-row">
        <button class="phone-dock-button" type="button" aria-label="静音">⌁</button>
        <div class="phone-dock-input">${state.key === "listening" ? "正在听…" : state.key === "paused" ? "草稿已保留" : "输入消息或继续说话"}</div>
        <button class="phone-dock-button primary" type="button" aria-label="麦克风">◉</button>
      </div>
    </div>
  `;
}

function render() {
  const state = stateByKey[currentStateKey];
  const modifierKey = $("#phone-modifier").value;
  const turnCompleted = modifierKey === "turnCompleted";
  renderHero(state, modifierKey);
  renderSizes(state, modifierKey);
  renderGallery(state);
  renderPhone(state, modifierKey);
  $("#compare-mascot").innerHTML = mascotHtml(state, 64, { variant: "full", halo: false, showAgent: true, turnCompleted, tokens: activityTokens });
  const phoneSelect = $("#phone-state");
  if (phoneSelect.value !== state.key) phoneSelect.value = state.key;
}

function stopDemo() {
  demoTimers.forEach((timer) => clearTimeout(timer));
  demoTimers = [];
}

function setState(key, options = {}) {
  if (!stateByKey[key]) return;
  if (!options.fromDemo) stopDemo();
  currentStateKey = key;
  syncActivityTokens(key);
  render();
}

function runDemo() {
  stopDemo();
  const sequence = [
    "transcribing",
    "understanding",
    "sending",
    "waiting",
    "thinking",
    "tooling",
    "thinking",
    "tooling",
    "replying",
    "speaking",
  ];
  const interval = 900;
  let index = 0;
  const step = () => {
    if (index >= sequence.length) return;
    setState(sequence[index++], { fromDemo: true });
    if (index < sequence.length) {
      demoTimers.push(setTimeout(step, interval));
    }
  };
  step();
}

function setupSelects() {
  const options = STATES.map(
    (state) => `<option value="${state.key}">${escapeHtml(state.name)} · ${escapeHtml(state.key)}</option>`,
  ).join("");
  $("#hero-state").innerHTML = options;
  $("#phone-state").innerHTML = options;
  $("#hero-state").value = currentStateKey;
  $("#phone-state").value = currentStateKey;
  $("#hero-state").addEventListener("change", (event) => setState(event.target.value));
  $("#phone-state").addEventListener("change", (event) => setState(event.target.value));
  $("#phone-modifier").addEventListener("change", () => render());
}

function setupToggles() {
  const themeToggle = $("#theme-toggle");
  const motionToggle = $("#motion-toggle");
  themeToggle.addEventListener("click", () => {
    const dark = document.documentElement.dataset.theme === "dark";
    document.documentElement.dataset.theme = dark ? "light" : "dark";
    themeToggle.setAttribute("aria-pressed", String(!dark));
    themeToggle.textContent = dark ? "深色预览" : "浅色预览";
  });
  motionToggle.addEventListener("click", () => {
    const next = !document.body.classList.contains("reduce-motion");
    document.body.classList.toggle("reduce-motion", next);
    motionToggle.setAttribute("aria-pressed", String(next));
    render();
  });
  const demoButton = $("#accumulate-demo");
  if (demoButton) demoButton.addEventListener("click", runDemo);
}

setupSelects();
setupToggles();
syncActivityTokens(currentStateKey);
render();
