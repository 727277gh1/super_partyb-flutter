# 个人助手「气泡勾勾」形象与通话页状态规格

状态（2026-12）：**设计规格与后续实现提案，尚未落地到代码**。当前实现仍是
`AssistantAvatar` 的字母头像 + 7 个 `AssistantAvatarMood`；本文定义把它升级为
产品内拟人化助手的目标形象、状态模型与完整流程。

## 1. 决策：产品内用气泡勾勾，品牌层用绎芒

- **产品内助手形象**：沿用成蹊产品 logo 的「气泡 + 对勾」轮廓，拟人化后称为
  「气泡勾勾」。品牌位仍可使用完整成蹊 logo；助手角色本体不再常驻胸口对勾，
  对勾只作为本轮 turn 完成的徽记出现，避免和嘴部语义冲突。源文件是
  `packages/spb_ui/assets/brand/logo.png`，组件是 `SpbLogo`；主色 `#00687A`，
  浅色气泡约为 `#E0F9FE`。
- **品牌层**：`../brand` 的绎芒（针线/光缝，`#006593` + `#F2C86C`）继续用于
  IdP、门户、营销物料，不进入产品内助理头像。两者按品牌文档的层级规则分开，
  不融合成同一个角色。
- **角色身份**：气泡勾勾代表客户端/助手的存在感；当前 Agent 的身份用名字、
  小角标或小色点表示。切换 Agent 时角色不变，避免用户觉得换了一个人。

选择气泡勾勾的原因：

| 维度 | 气泡勾勾（成蹊） | 绎芒 |
|---|---|---|
| 造型 | 圆润气泡 + 左下尾巴，对勾可作为独立徽记分离 | 线性、锐利、抽象 |
| 语义 | 对话、倾听、turn 完成 | 理线、编排、守卫 |
| 小尺寸 | 36/48dp 仍能识别气泡轮廓与表情 | 24px 以下需要专门简化版 |
| 色彩层级 | 产品层 `#00687A` | 品牌层 `#006593` |
| 拟人化 | 高：气泡是身体，尾巴是手脚/尾巴，对勾不占脸部 | 低：加五官会破坏几何语义 |

## 2. 形象设计

### 2.1 方案对比

| 方案 | 做法 | 优点 | 问题 | 结论 |
|---|---|---|---|---|
| A. 角色徽章版 | 青绿圆底 + 浅气泡 + 极简眼睛；完整成蹊 logo 仍用于品牌位 | 小尺寸最清晰，不把对勾误读为常驻状态 | 没有完整拟人感 | 作为 36dp 小尺寸版本 |
| B. 气泡团子版 | 气泡做身体，尾巴做小尾巴，加极简眼睛和嘴；对勾独立为 turn 完成徽记 | 圆润、亲和、可表达情绪，与 logo 同源 | 需要控制五官比例 | **推荐主方案** |
| C. 勾勾精灵版 | 对勾本身做身体/头部，气泡做光环 | 独特性强 | 容易丢掉「对话气泡」语义，小尺寸难读 | 不推荐作为主形象 |
| D. 外圈状态层 | 气泡团子外围加外圈、状态徽记、滑动圆点与信息流 | 适合表现思考、工具执行、Agent 流程 | 单独做会变成装饰，不是角色 | 作为状态层叠加在 B 上 |

最终形态是一套**三层角色系统**：A 角色徽章做小尺寸，B 气泡团子做完整角色，
D 外圈徽记/滑动圆点/信息流做状态层；对勾独立于角色本体，只表达 turn 完成。

### 2.2 推荐造型规格

- 主体：保留 logo 的圆润气泡，左下角保留气泡尾。
- 比例：接近圆形，尾巴约占整体宽度的 20%–25%。
- 脸部：两只小胶囊眼 + 极简小嘴；对勾不放进脸部或胸口，避免被读成第二张嘴或胡须。
- 完成徽记：青绿对勾只在 turn 完成时以独立小徽记出现在外圈左上角，不常驻角色本体；
  普通确认、发送成功、工具步骤完成不复用它。
- 五官尺寸：36dp 只保留眼睛；48dp 保留眼睛、嘴可省略；64dp 以上完整眼睛 + 嘴。
- 不画：头发、衣服、完整四肢、复杂腮红、耳朵、机械关节。
- 尾巴：负责摆动、指向和情绪，是主要「肢体语言」。
- 外圈：采用木星环式倾斜椭圆，朝向为左上到右下，右下端与 Agent 角标重合；
  分为后景环与前景环，前景环、状态徽记与滑动圆点绘制在气泡本体与尾巴之上，避免尖角
  遮挡；小尺寸只保留简化环。

### 2.3 尺寸分档

| 尺寸 | 形态 |
|---|---|
| 36dp 顶栏/列表 | 角色徽章：青绿圆底 + 浅气泡 + 极简眼睛，不画嘴；不常驻对勾 |
| 48dp 小尺寸 | 简化气泡 + 眼睛（嘴可省略），无外圈粒子；turn 完成时叠加小对勾徽记 |
| 80dp 详情展开 | 完整气泡团子 + 倾斜外圈、Agent 角标；turn 完成时叠加外圈对勾徽记 |
| 96dp 紧凑/横屏 | 完整气泡团子 + 倾斜外圈、Agent 角标；turn 完成时叠加外圈对勾徽记 |
| 144dp 有正文预览 | 完整团子 + 光晕/倾斜外圈状态动效/信息流，把高度让给要读的字 |
| 180dp 通话主区 | 完整团子 + 光晕/倾斜外圈状态动效/信息流，承担主要状态表演；turn 完成时叠加外圈对勾徽记。头像盒子是星环的包围盒，气泡本体只占约 73%，所以 180dp 时角色本体约 130dp |

画布已经随头像等比放大，局部微动效的额外倍率 `motionScale` 从 64dp 的 1×
线性增加到 180dp 的 1.25× 后封顶。短反应的 dp 位移以 96dp 为 1×，限制在 .6×–1.25×。

### 2.4 配色与材质

- 气泡身体：浅青白，接近 logo 的 `#E0F9FE` 一档；浅色主题实际使用略深一档
  `#d8f3fa` 与白色卡片拉开层次。
- 主色/眼睛/外环/完成徽记：产品层墨青 `#00687A`，主题里走现有品牌/主题令牌。
- 深色主题要把气泡、五官、外圈拆成独立令牌：气泡不能直接复用接近卡片的深色
  surface，五官不能与外圈共用同一种亮青色；否则容易变成深底上的发光空槽。
  推荐深色下使用浅气泡 + 深色五官，并保留独立的外圈对比色与更高的高光透明度。
- 浅色主题保持「五官 > 描边 > 外圈」层级：五官用比描边深一档的墨青 `#005663`，
  外圈沿用品牌青但以低透明度降权，高光透明度从 0.65 降到 0.55；暖色/错误/
  禁用状态同步加深五官并提高对比。
- 主体固定：气泡底色/描边/五官/星环本体只随浅色/深色主题变化，不随业务状态
  换色、换线宽或换透明度；暖橙、错误红等状态色只进入星环上的动画层。
- 需要用户处理时：用产品暖强调色做一个小提示点或叠加弧，不把整个角色染成
  橙色；工具执行滑动圆点也用暖橙标识，但仍不把气泡本体染橙。
- 错误：错误色用于叠加弧/`!` 徽记与文案，但主体不变，必须同时有文案和重试入口。
- 禁用/不可用：主体保持原样，星环上叠加低透明度虚线弧。
- 角色身份角标：与主体配色区分，但不要引入第三种蓝。

### 2.5 动效原则

- 一次状态切换只做一个主动作，最多加一个辅助细节。快速切换时只等当前表情
  或修饰位过渡播完，再切到最新状态；过期中间状态直接跳过，不加速、不重启整只头像。
- 本体保持稳定，状态主要由眼睛、尾巴、外环、光晕表达；对勾只表达 turn 完成，
  不参与连续进度动画。整体不做每次状态切换的缩放脉冲，只做有限姿态/交叉
  过渡，星环上的状态徽记、滑动圆点、扫描弧/喇叭/等待点和信息流承担主要变化。
- 星环属于固定主体：几何、倾角、线宽、透明度、底色与 Agent 角标全程不变；
  状态变化只发生在星环上的动画层（状态徽记、滑动圆点、扫描弧/喇叭/等待点、流线、叠加光晕/虚线弧）。
- 外圈是主要的状态层：小尺寸只保留简化环，64dp 起才绘制状态徽记、扫描弧/
  喇叭/等待点、滑动圆点和信息流；不再用空心/实心节点堆叠，外圈细节不能压过
  气泡本体和主文案。
- 不使用无限循环动画。持续活动阶段共用 1200ms 心跳（`SpbDuration.pulse`），
  切换思考、工具或修饰位不重置时钟。离开持续阶段、减少动效或销毁时取消心跳；
  空闲与倾听不启动心跳。
- **同一心跳，分开节奏**：星环扫描、等待点、喇叭与播报嘴形每拍走 980ms。
  主体首拍用 980ms 从中心摆到一侧，此后每两拍换向（2180ms 行程 + 220ms
  端点静止），4.8s 往返一次。余弦插值让端点速度为零；静止窗口内不请求帧，
  `pumpAndSettle` 能结束。心跳不重播主体入场、高光和五官形变。
- **真实信号只推进相位与幅度，不重置控制器**：倾听 / 转写用真实 `inputLevel`
  直接调星环光晕与扫描弧的宽度、亮度；回复用流式正文长度推进信息流相位；
  思考 / 工具用真实步骤变化发新的滑动小球（仅在途无同类小球时，在途小球走到
  终点淡出，不拉回起点）；小球行程 1500ms，每两拍尝试补发。音频帧、播放进度、
  每个 SSE 增量都不得 `forward(from: 0)`，否则控制器永远停在起点附近，视觉上
  就是随数据抖动。没有真实变化时由心跳维持轻微活动感。
- 减少动效时静态表情 + 文案，信息不能丢。
- 不让角色遮挡停止、跳过、静音、切键盘这些关键控制。
- 角色动效使用 `RepaintBoundary` 隔离；音频帧不触发整页重建。
- 主体入场 800ms，正弦摆动直接使用线性时间相位，左右峰值相隔 400ms；
  不再叠加 cubic 缓动挤压中段。主体和高光（1000ms）在活动阶段切换时可以
  沿原动作收尾，不占用状态序列。思考↔工具只切星环，不重播主体。
- 角色时长取 `SpbDuration.avatar*`。主阶段形变和嘴部过渡 480ms，仅修饰位
  脉冲 320ms。减少动效时直接显示最新状态，电平和流式增量不驱动动画。
- 五官切换是**形变**，不是两张脸的透明度交叉（480ms，`easeInOutCubic`）：胶囊眼
  （圆眼 / 睁大 / 向上看 / 向右上看 / 向侧看）直接插值位置与大小；线条眼（闭眼 /
  笑眼 / 下垂眼）与圆嘴走「先闭后开」——前半段压成线，后半段展开成新形状，
  看起来是眨眼后换表情。眼部微动 280ms，持续阶段每四拍触发一次。
  一次性短反应（400ms，发送 / 出错 / 换形态）只在阶段序列空闲时播放，
  与阶段切换同时发生时只保留阶段动效。高光、眼睛、嘴巴分别延迟各自时长的
  8% / 12% / 16% 错峰入场。

**各主阶段动效清单**（64dp 起完整启用；36dp 只保留徽章眼睛与完成对勾，
48dp 只保留简化气泡/眼睛与完成对勾）：

| 主阶段 | 主体微动效 | 眼睛/嘴巴 | 星环与其他 |
|---|---|---|---|
| `unavailable` | 静止 | 闭眼、平嘴 | 低透明度虚线环；无活动小球 |
| `idle` | 呼吸（轻微上浮 + 1.2% 缩放） | 眨眼（open）、微笑 | 仅固定星环；高光呼吸 |
| `connecting` | 充气（上浮 + 1.8% 缩放） | 眨眼（open）、平线嘴 | 左上麦克风徽记 + 有限脉冲与声波刻度；无节点 |
| `listening` | 呼吸 + 真实 `inputLevel` 驱动的 1.02–1.026 缩放 | 睁大眼（wide，随电平微调）、微笑 | 前景弧光晕随真实电平变亮变粗；无活动小球 |
| `transcribing` | 上浮（dy -1.2） | 向上看（up 眨眼）、平线嘴 | 前景星环扫描弧扫过并淡出，真实输入电平增强扫描；不再画脸上扫描线、无节点 |
| `understanding` | 左右轻摆（持续轻摆 + 入场 dx 1.0 / 1.2°） | 眼睛向右上看（upRight）、思考嘴（think） | 无节点 |
| `awaitingUser` | 轻推（上浮 + 1% 缩放） | 眨眼（open）、平嘴 | 暖色叠加弧 + 左上问号徽记；无节点 |
| `sending` | 上提（dy -2） | 与理解中相同：眼睛向右上看（upRight 眨眼）、思考嘴（think） | 无节点 |
| `waiting` | 脉冲（持续轻摆 + 入场 1% 缩放） | 向上看（up）、平线嘴 | 气泡与 Agent 右侧的星环三个小点依次闪动，每拍一段、连着走 |
| `thinking` | 思考（持续轻摆 1.2° + 入场上浮） | 向上看（up）、平线嘴 | 只保留一个品牌青滑动圆点（沿前景弧、工作脉冲与拖尾，终点前淡出移除）；无节点 |
| `tooling` | 工作晃动（持续轻摆 1.2° + 入场上浮） | 向上看（up）、平线嘴 | 只保留一个暖橙滑动圆点（沿前景弧、工作脉冲与拖尾，终点前淡出移除）；无节点 |
| `replying` | 上浮（持续轻摆 + 入场 dy -1.5） | 笑眼（happy）、微笑 | 前景弧流动信息流（45→170°，`flowMotion` 与流式正文长度共同驱动）；清空活动小球队列 |
| `preparingSpeech` | 脉冲（1.5% 缩放） | 眨眼（open）、平嘴 | 左上喇叭徽记 + 声波有限脉冲；气泡与 Agent 右侧的星环三个加载点依次闪动 |
| `speaking` | 播报摆动（持续轻摆 1.5° + 1% 缩放） | 笑眼（happy）、圆嘴（o）随星环每拍开合 | 左上喇叭徽记 + 声波与嘴形同步脉冲；无流动点/节点 |
| `paused` | 静止（基线 dy +2） | 闭眼、平嘴 | 无局部动效；固定星环 |
| `error` | 静止 | 下垂眼（sad）、平嘴 | 错误色叠加弧 + 左上 `!` 徽记 |

修饰位与辅助层：高光随持续轻摆一起呼吸；
修饰位变化触发一次有限脉冲；加载/重试（`attachmentsLoading`/`retrying`）
用虚线弧相位移动，`partialTts` 信息流改为分段虚线，`turnCompleted` 在左上
出现对勾徽记；辅助徽记按 `cue` 优先级只显示一个，缩放从 .76 到 1。

### 2.6 表演边界：功能性表情，不做情绪拟人

角色可以亲和，但不要把运行状态演成强烈人类情绪：

- 思考不一定要「皱眉」；用视线偏移、动作收敛表达专注。
- 错误不一定要「哭泣」；用稳定的下垂眼、错误环和明确文案表达等待处理。
- 工具执行不一定要「兴奋」；用沿星环滑动的暖橙圆点表达正在做事。
- 等待不一定要「焦虑」；用停住、看向用户表达需要决定。
- 取消不一定要「失望」；用动作收拢回到空闲。

目标是**功能性表情**：让用户看懂系统正在做什么、现在轮到谁行动，而不是让用户
误以为系统拥有真实情绪或判断。

### 2.7 统一视觉语法与对勾不变式

所有阶段共用一套视觉语法，避免每个状态各画一套互不相关的动画：

| 阶段 | 主要视觉载体 | 视觉含义 |
|---|---|---|
| 听取 | 星环叠加光晕随真实音量变化，眼睛专注 | 我正在接收你的声音 |
| 转写 | 前景星环扫描弧扫过并淡出，不遮脸 | 我正在把声音变成文字 |
| 理解 | 眼睛向右上看 + 思考嘴 | 我正在分析你的意图 |
| 工具执行 | 暖橙滑动圆点沿前景弧工作 | 我正在做具体工作 |
| 回复 | 外圈出现流动点（Agent → 客户端） | 我正在生成回答 |
| 播报 | 星环信息流 + 嘴形/播放状态变化 | 我正在把回答说出来 |
| 等待用户 | 外圈出现问号徽记，角色停住看向用户 | 现在需要你决定 |
| 本轮完成 | 外圈左上角出现对勾徽记 | 这一轮已经完成 |

**外圈状态语法**

外圈不是装饰，而是客户端可读的状态轨道：

- 造型：倾斜椭圆（木星环式），朝向为左上到右下，分后景环与前景环；后景环
  在气泡后方，前景环在气泡本体与尾巴上方。对话尖角不能遮住前景环、状态徽记或
  徽记。右下端经过 Agent 角标，左上端承载问号/对勾/错误徽记。星环本体的
  几何/线宽/透明度/品牌色固定，不随阶段交叉替换或换色。
- 开麦中：左上麦克风徽记，进入时带有限脉冲与声波刻度。
- 识别中：前景星环扫描弧扫过并淡出；不画遮脸扫描线，不使用空心节点。
- 理解中/发送中：眼睛向右上看 + 思考嘴；不使用节点。
- 等待回复：气泡与 Agent 右侧的星环三个小点依次闪动等待状，结束后稳定可见。
- 思考中/工具调用：各只保留一个沿前景弧滑动的圆点（思考品牌青、工具暖橙），
  带有限工作脉冲与短拖尾；不再使用空心/实心节点。
- 准备语音：左上喇叭徽记 + 气泡与 Agent 右侧星环的三个加载点；播报中：嘴巴开合 + 左上喇叭徽记与声波动效；播报不再叠加流动点。
- 问号：`awaitingUser`，需要确认/选择/重说；暖色叠加弧 + 问号，不叠其他进度图形。
- 对勾：只用于 `turnCompleted`，位于外圈左上角；不在普通确认或单个工具步骤
  完成时出现。
- 信息流：`replying` / `speaking` 时前景弧出现流动点，表示 Agent → 客户端的
  输出信息流；它不是连续进度条，不伪造百分比。
- 累积活动小球：`thinking` / `tooling` 快速切换时不重启整只头像，从 Agent 右下端
  沿前景弧发出小球；思考用品牌青，工具用暖橙。小球在滑动中带一次有限的工作脉冲
  （光晕外扩 + 短拖尾），到达终点前淡出并从队列移除，不在星环上留下常驻圆点；
  每两拍尝试补发新的瞬时小球，同样会消失，因此不会持续累积。`waiting` 使用
  气泡与 Agent 右侧星环三点闪动，不再发出思考小球。同类小球去重，最多保留
  「思考在前、工具在后」的活跃队列，动画允许滞后状态；进入 `replying` /
  `speaking` / `preparingSpeech` 时立即清空队列，跳过尚未展示的中间状态。减少
  动效时不生成活动小球，保留静态徽记与文案。
- 错误：错误色叠加弧 + `!` 徽记；不画对勾，主体不换色。
- 小尺寸（36/48dp）不启用外圈状态动效、徽记与信息流，只保留简化环；避免缩小后
  变成噪点。减少动效时保留静态徽记/等待点/喇叭，信息流停住。

对勾只表达 turn 完成，不再作为常驻胸口徽记；保持以下不变式：

- 不常驻：默认角色本体没有对勾，只有本轮 turn 完成时才在外圈左上角出现独立徽记。
- 永远保持完整轮廓，不变形成进度条、叉号、笑脸或「破碎勾」。
- 错误状态不出现对勾；用错误环、提示点与文案表达。
- turn 完成时对勾徽记有限出现/脉冲一次，持续到下一轮开始；不持续发光。
- 工具执行进度用暖橙滑动圆点表示，不让对勾旋转成加载图标。
- 普通确认、发送成功不使用 turnCompleted 对勾；工具执行不再使用节点内小对勾，
  避免把「单个步骤」和「整轮完成」混为一谈。

> turnCompleted 大对勾只表达「本轮 turn 完成」。外圈滑动圆点、扫描弧、等待点、
> 喇叭与信息流表达「当前运行状态」，眼睛和嘴表达注意力与表达状态。
> 成蹊完整 logo 的对勾仍属于品牌位，不属于助手角色的常驻表情。

### 2.8 Agent 身份角标规范

气泡勾勾代表客户端/助手，当前 Agent 的身份只用角标、名字或小色点表达；两者
不能合并成同一张脸。

**位置与尺寸**

| 头像尺寸 | 角标尺寸 | 放置 | 说明 |
|---|---|---|---|
| 180/144dp 通话主区与预览 | 24dp | 右下角，压在头像外沿 | 完整显示 Agent 首字母/图标 |
| 80/96dp 详情/紧凑 | 20dp | 右下角 | 仍可显示首字母/图标 |
| 48dp 小尺寸 | 16dp | 右下角 | 空间不足时只显示色点或省略 |
| 36dp 顶栏/列表 | 不显示 | — | 由名字或 tooltip 表达 |

**内容与样式**

- 内容优先级：Agent 图标/头像 → Agent 首字母（1–2 字符）→ 中性色点。
- 角标使用独立的圆形底、1dp 描边和主题文字色，不跟随状态环变色。
- 状态色（错误/暖色提示/成功）不复用为 Agent 角标色，避免把「谁在服务」
  和「当前在做什么」混在一起。
- 深色主题下角标底色用深色 surface，不使用纯白圆底；浅色主题下保持足够
  对比度。
- 角标不投影或只使用极轻阴影，不抢主体表情与完成徽记。

**交互与语义**

- 角标本身不单独成为焦点；点击头像或角标仍打开「助手信息」入口。
- 头像的语义标签保持「当前助手：<Agent 名称>」，不重复播报角标字母。
- 切换 Agent 时角标做一次有限淡入/缩放（遵循 `SpbMotion`，减少动效时直接
  切换），不改变气泡勾勾本体，不打断回复或播报。
- 没有可用 Agent 身份时隐藏角标，保留默认助手文案，不显示空圆或问号。
- 视觉角标可以小于 48dp，但可点击区域仍按 48dp 处理。

**与状态提示的分工**

- Agent 角标固定在右下端星环上；turn 完成对勾徽记/待确认问号固定在倾斜外圈
  左上端；错误 `!` 也在外圈徽记位；确认/错误提示点放在文案旁，三者不共用同一位置。
- 文本模式下若顶栏空间不足，只保留 Agent 名称，不叠加第二个角标。

## 3. 状态模型

### 3.1 主阶段 + 修饰位

不要把全部组合塞进一个巨型枚举。建议用一个「主阶段」加若干「修饰位」：

```text
主阶段 stage：
unavailable / idle / connecting / listening / transcribing /
understanding / awaitingUser / sending / waiting / thinking /
tooling / replying / preparingSpeech / speaking / paused / error

修饰位：
muted / needsConfirmation / needsChoice / historyReview /
textMode / reducedMotion / background / dragging /
attachmentsLoading / oversizedAttachment / editPending /
fillBusy / retrying / blockedByMainWindow / partialTts / turnCompleted
```

### 3.2 主阶段表

| 主阶段 | 对应现有状态源 | 气泡勾勾表现 | 主文案/用户动作 |
|---|---|---|---|
| `unavailable` | `voiceActivation == null`、无语音端点、`!continuousActive` 且不可开麦 | 半透明、闭眼、虚线外环；无节点 | 麦克风未开启/不可用 |
| `idle` | 有语音端点但未开始听、文本模式空态 | 圆眼、平静、柔和外环；无节点、无完成徽记 | 空闲/等待开始 |
| `connecting` | `VoiceActivationPhase.starting`、`enrolling`、`_continuousStarting` | 眼睛睁看，星环固定；左上麦克风徽记 + 脉冲 | 开麦中/声纹录入 |
| `listening` | `VoiceActivationPhase.listening/recording` + `continuousMode` | 眼睛专注，星环叠加光晕随 `inputLevel` 变化 | 请说/正在听 |
| `transcribing` | `VoiceActivationPhase.transcribing`、`pendingToken`、`ContinuousVoicePhase.processing` | 眼睛向上看，前景星环扫描弧扫过并淡出，不遮脸 | 正在识别语音 |
| `understanding` | `_decideBusy`、`_editBusy`、`review`、本地语音解析 | 眼睛向右上看、思考嘴；气泡轻摆 | 正在理解/处理中 |
| `awaitingUser` | `_pendingVoiceConfirmation`、`_pendingVoiceAction`、`_decisions.hasUnresolved`、`_editSession.retryInstruction` | 角色停住看用户，暖色叠加弧；外圈左上角出现问号徽记，不叠其他图形 | 需要你确认/需要选择/请重说 |
| `sending` | `_busy`、`ReplyPlaybackStage.sending`、提交请求进行中 | 身体轻微上提，尾巴向上；眼睛向右上看 + 思考嘴（同理解中） | 发送中 |
| `waiting` | 已提交但还没有正文/步骤，`ReplyPlaybackStage.waiting` | 眼睛看向侧上方；气泡与 Agent 右侧的星环三个小点依次闪动等待，显示真实耗时 | 等待回复 |
| `thinking` | `_currentReply.loading` 且没有 running step；`QuickCaptureReplyTask.thinkingStatus` | 眼睛看向侧上；只保留一个品牌青滑动圆点 | 正在思考 |
| `tooling` | `_currentReply.steps` 有 `ReplyActionState.running`；`assistantRunningStep` | 只保留一个暖橙滑动圆点，沿前景弧带工作脉冲与拖尾 | 正在查看文件/搜索/执行命令/修改文件… |
| `replying` | `_currentReply.text` 流式增长且 `!textComplete` | 眼睛弯起，尾巴随正文轻摆；外圈出现 Agent → 客户端信息流 | 正在回复/仍在生成回复 |
| `preparingSpeech` | 正文完成、TTS 准备中、`AssistantTtsState.preparing`、旁白播放 `thinking` | 平嘴，左上喇叭徽记 + 声波脉冲，气泡与 Agent 右侧星环的三个加载点闪动，显示「正在准备语音」 | 正在准备语音回复 |
| `speaking` | `_isReplyPlaying`、`ReplyPlaybackStage.playing`、`AssistantTtsState.playing` | 尾巴像声波摆动，外圈信息流继续，嘴型简单开合 | 正在回答/播报中；显示「说停可打断」 |
| `paused` | `ContinuousVoicePhase.paused`、`voice.continuousIdle`、暂停听写 | 闭眼、星环无额外动效；主体不换色 | 已暂停，草稿已保留 |
| `error` | `VoiceActivationPhase.error`、`HintKind.error`、提交失败、转写失败、回复失败/超时 | 眼睛下垂，错误色外环 + `!` 徽记；不显示对勾 | 出错/转写失败/等待超时；重试/重说/跳过 |

### 3.3 修饰位表

| 修饰位 | 触发 | 表现 |
|---|---|---|
| `muted` | `_mutedDuringReply`、播报中关麦 | 角色旁加静音小徽记；文案「播报中·已关麦」/「等待回复·已关麦」 |
| `needsConfirmation` | `_pendingVoiceConfirmation != null` | 暖色提示点 + 确认卡；优先级高于普通进度 |
| `needsChoice` | `_pendingVoiceAction != null` | 角色停顿看用户 + 内联选项 |
| `historyReview` | `_selectedTurn != null` | 角色变静、显示「回看」角标；播报不可用 |
| `textMode` | `VoiceHandsFreeDeliveryMode.text` | 头像缩为顶栏小徽章，状态环仍更新但不做大幅表演 |
| `reducedMotion` | `MediaQuery.disableAnimations` / `SpbMotion` | 静态表情 + 文案，不丢状态信息 |
| `background` | 页面不可见/应用后台 | 暂停环境动画与光晕，避免耗电 |
| `dragging` | `_dragging` | 角色看向拖入区域，显示「松开即可添加文件」 |
| `attachmentsLoading` | `_attachments.loading` | 外环变成加载环，禁用发送 |
| `oversizedAttachment` | `_hasOversizedAttachment` | 错误提示点，文案提示先移除超限附件 |
| `editPending` | `_editSession.hasPending` / `retryInstruction` | 角色旁出现编辑标记，等待改写确认 |
| `fillBusy` | `_fillBusy` / `_fillMode` | 思考态 + 输入区忙碌，禁止提交 |
| `retrying` | `QuickCaptureReplyTask.retryStatus`、转写重试 | 外圈虚线弧做一次有限重试扫描，文案「暂时无法读取回复，正在重试…」 |
| `blockedByMainWindow` | `QuickCaptureReplyTask.pendingStatus` | 等待态加「需在主窗口处理」标记，不假装仍在执行 |
| `partialTts` | `QuickCaptureTtsStatus.partial/timedOut` | 播报态加虚线/分段提示，文案说明语音可能缺失 |
| `turnCompleted` | 本轮 turn 完成（回复/任务完成信号，具体映射实现时对齐现有完成状态） | 外圈左上角出现青绿对勾小徽记，表情不变；新一轮/重新监听时清除；不进入普通进度态 |

### 3.4 状态优先级

同一时刻只显示一个主阶段，冲突时按优先级裁决：

```text
error
  > awaitingUser（确认/选择/重说）
  > speaking
  > sending
  > tooling
  > thinking / waiting
  > transcribing / understanding
  > connecting
  > listening
  > paused
  > idle
  > unavailable
```

`muted / historyReview / textMode / reducedMotion / partialTts / turnCompleted`
是修饰位，不抢主阶段。

### 3.5 正交状态源与视觉派生

真实运行时，能力、采集、任务、交付和用户状态可能同时存在。内部保持正交，
只在视觉层派生，避免把全部组合压成一个巨型枚举：

| 维度 | 示例 | 是否直接成为主阶段 |
|---|---|---|
| 能力状态 | 麦克风可用/不可用/权限被拒 | 不可用时是 `unavailable`，其余否 |
| 采集状态 | 未监听/监听/录音/转写 | 是，映射到 `idle` 至 `transcribing` |
| 任务状态 | 发送/等待/思考/工具执行/回复 | 是，映射到 `sending` 至 `replying` |
| 交付状态 | 无音频/准备音频/播报/静音 | 播报/准备是主阶段，静音是修饰位 |
| 用户状态 | 等待确认/等待选择/回看历史 | 等待确认/选择是 `awaitingUser`，回看是修饰位 |

视觉层只输出：

```text
一个主视觉状态
最多一个辅助徽记
一条主文案
一个主要操作
最多两个辅助操作
```

例如「正在播报 + 已关麦 + 还有工具步骤」只派生为：

```text
主状态：speaking
修饰位：muted
主文案：正在播报
辅助徽记：已关麦
主操作：停止播报
```

不因为修饰位叠加而生成组合爆炸的独立角色表情。

### 3.6 状态可操作性矩阵

每个状态必须明确用户能做什么，尤其是「停止」到底停什么：

| 状态 | 主操作 | 次操作 | 可否打断 | 可否恢复 |
|---|---|---|---|---|
| `listening` | 停止听取 | 查看草稿 | 是 | 是 |
| `transcribing` | 取消本句 | 重录 | 是 | 否 |
| `awaitingUser` | 确认/选择 | 取消 | 是 | 视情况 |
| `waiting` | 停止等待 | 查看详情 | 是 | 否 |
| `thinking` | 停止任务 | 查看进度 | 视协议 | 视协议 |
| `tooling` | 停止任务 | 查看当前步骤 | 必须明确 | 视工具 |
| `replying` | 停止生成 | 复制已生成内容 | 是 | 视服务端 |
| `speaking` | 停止播报 | 跳过/静音 | 是 | 可重播 |
| `error` | 重试 | 重说/保留草稿 | 不适用 | 是 |
| `paused` | 继续监听 | 丢弃草稿 | 不适用 | 是 |

需要固定以下语义：

- 「停止」是停止播报、停止客户端等待，还是取消服务端任务，必须在文案和
  操作结果里说清楚。
- 「跳过」是跳过当前语音，还是跳过当前回复，不能在不同状态复用同一含义。
- 「重试」默认不静默重发；发送类失败先保留草稿并让用户确认。
- 「取消」之后草稿、附件和已生成正文是否保留，必须逐状态定义。

### 3.7 状态可信度与过期保护

角色不能长时间停在一个看似正在工作的状态。每个动态状态建议携带：

```text
enteredAt
lastEventAt
source
isStale
fallbackStage
```

回退规则：

- `thinking` 超过阈值没有新事件时显示「仍在处理中」，而不是无限旋转。
- `speaking` 播放器失去状态时回落到「语音播放异常」，不能继续做播报动画。
- `listening` 麦克风权限被撤销时立即切换 `unavailable`。
- `tooling` 当前步骤没有完成事件时显示「仍在等待当前步骤」，不伪造进度。
- 页面进入后台时冻结光晕和粒子，回前台后再按真实状态恢复。

> 每个动态表现都必须能回答：由哪个真实信号驱动、信号多久没更新、失效后显示什么。

### 3.8 风险与确认层级

需要用户确认的动作按影响分层，不使用同一种视觉强度：

| 类型 | 示例 | 表现 |
|---|---|---|
| 普通确认 | 选择 Agent、确认改写草稿 | 普通内联确认 |
| 有副作用 | 发送消息、执行工具 | 角色停住 + 明确主按钮 |
| 高风险 | 删除、外部打开、敏感本地能力 | 阻塞式确认，不能只靠语音一句话 |

确认卡至少显示：要执行什么、作用对象是什么、是否会发送/修改/打开外部内容、
取消后草稿是否保留。不能只显示「需要你确认」。

## 4. 完整流程状态

### 4.1 主流程：从进入到回到监听

```text
进入助手页
  ├─ 无语音端点 → unavailable（麦克风未开启/不可用）
  └─ 有端点 → idle / 恢复上次形态
        ↓ 开始听 / 唤醒
     connecting（开麦中）
        ↓
     listening（正在听，inputLevel 驱动）
        ├─ 用户暂停/空闲超时 → paused
        └─ 静音收句
              ↓
     transcribing（正在识别语音）
        ↓
     understanding（理解/改写/决策）
        ├─ 没听清/结果过期 → awaitingUser（请重说/重试/重说这一句/跳过）
        ├─ 需要确认 → awaitingUser（需要你确认）
        ├─ 需要选择 → awaitingUser（需要选择）
        └─ 草稿可发送
              ↓
     sending（发送中）
        ├─ 发送失败/被拒 → error（保留草稿，可重试）
        └─ 已提交
              ↓
     waiting（等待回复）
        ├─ 任务等待主窗口确认 → waiting + blockedByMainWindow
        ├─ 读取回复暂时失败 → waiting + retrying
        └─ Agent 开始工作
              ↓
     thinking（正在思考）
        ├─ 有 running 工具步骤 → tooling（正在查看/搜索/执行/修改…）
        ├─ 工具失败 → tooling + error 提示点，但仍继续
        └─ 正文开始流式输出
              ↓
     replying（正在回复）
        ↓ 正文完成
     preparingSpeech（准备语音）
        ├─ 语音不可用/未开启/失败 → 正文保留，结束等待
        └─ 有可播音频
              ↓
     speaking（正在播报）
        ├─ 说「停/跳过」或点停止 → 结束播报
        ├─ 说「不播了/静音」 → muted，正文保留
        └─ 播报结束
              ↓
     本轮 turn 完成 → turnCompleted（外圈左上角对勾徽记）
              ↓
     恢复 listening
        ├─ 开始新一轮 / 重新监听 → 清除对勾徽记
        └─ 或 paused / idle
```

> 对勾只标记「本轮 turn 完成」。正文完成但语音仍在播报时也可先出现
> `turnCompleted`，由实现对齐现有完成信号；普通确认、发送成功、单个工具
> 步骤完成不显示对勾。

### 4.2 分支流程

**用户确认/选择分支**

```text
awaitingUser（需要你确认 / 需要选择）
  ├─ 确认 → 继续执行原动作
  ├─ 选择某一项 → 继续执行
  ├─ 取消 → idle/listening，提示已取消
  └─ 超时/状态变化 → 提示重新说一次
```

**转写失败/没听清分支**

```text
transcribing / understanding
  ├─ 转写失败 → error（转写失败）
  │     ├─ 重试转写 → transcribing
  │     ├─ 重说这一句 → listening
  │     └─ 跳过这句 → listening
  ├─ 没听清/无法解析 → awaitingUser（请重说）
  └─ 结果过期 → 提示「这句结果已过期，草稿未变」，回到 listening
```

**回复失败/超时分支**

```text
waiting / thinking / replying / preparingSpeech
  ├─ 等待超时 → error/hint：等待回复超时；保留已取得正文
  ├─ 回复失败 → error/hint：等待回复失败；不自动重发
  ├─ 语音部分可用 → partialTts：正文保留，提示部分语音缺失
  └─ 用户停止等待 → 保留已取得内容，提示消息仍在服务端处理
```

**播报打断分支**

```text
speaking
  ├─ 用户说「停」/点停止 → 停止播报，按策略回到 listening 或保持暂停
  ├─ 用户说「跳过」 → 跳过剩余播报
  ├─ 用户说「不播了」 → muted，本次不再自动播报
  └─ 用户直接说话 → 打断播报，进入 listening/处理中
```

打断或跳过只结束播报，不伪造 turn 完成对勾；只有本轮实际完成时才出现
`turnCompleted` 徽记。

**回看历史分支**

```text
当前轮次
  └─ 点历史轮次 → historyReview
        ├─ 角色静止、显示「回看」角标
        ├─ 播报按钮不可用
        └─ 点「回到最新」 → 回到当前轮次状态
```

**文本/语音形态切换**

```text
voice ⇄ text
  - 共享同一会话、草稿、回复、播放
  - 播放器跨形态保持同一实例，不打断播报
  - 语音模式：大气泡勾勾 + 通话控制坞
  - 文本模式：顶栏小徽章 + 对话流 + 展开输入区
```

### 4.3 语音专属状态细节

**正在听，但没有检测到有效人声**

不能只根据麦克风音量动画。环境噪声也会让 `inputLevel` 变化，建议区分：

```text
麦克风有信号 ≠ 用户正在说话
```

- 有麦克风电平但没有 VAD：外环低幅度，文案「请说」。
- 检测到人声：外环随音量扩大，文案「正在听」。
- 收句等待：尾巴回收，文案「正在识别」。

**播报中被打断**

```text
speaking
  → 用户说「停」 → listening / paused
  → 点击跳过 → listening / paused
  → 用户开始说新内容 → listening
```

不要在 `speaking` 和 `listening` 之间插入短暂的 `idle`，否则角色会像「断电」。

**TTS 不完整**

`partialTts` 除了视觉虚线，还要说明：已经播报了哪一部分、剩余内容是否可以
重播、是否自动回到监听、是否保留完整文字回复。

### 4.4 首次使用与权限流程

```text
首次进入
  → 说明语音模式用途
  → 请求麦克风权限
  → 权限允许 → idle
  → 权限拒绝 → unavailable + 去设置入口
  → 用户跳过 → 文字模式
```

- 不在一进入就自动播放长引导或自动开麦。
- 首次展示一次短说明，并提供「语音模式怎么用」入口。
- 明确「说停可打断」以及语音内容会被转写并用于当前对话。
- 用户拒绝权限后仍可使用文字模式。

## 5. 与现有代码的映射和边界

当前已有的状态源：

- `VoiceActivationPhase`：`off / starting / enrolling / listening / recording /
  transcribing / review / paused / error`
- `ContinuousVoicePhase`：`off / listening / processing / paused / error`
- `ReplyPlaybackStage`：`idle / sending / waiting / playing`
- `CurrentReplySession`：`loading / text / textComplete / steps / progress /
  elapsed / ttsStatus`
- `AssistantTtsState`：`hidden / preparing / thinking / playing / ready /
  muted / unavailable`
- `QuickCaptureTtsStatus`：`completed / partial / disabled / failed /
  timedOut / cancelled / unavailable`
- `ReplyAction`：`read / search / find / command / edit / write / web / other`
- `ReplyActionState`：`running / completed / failed`
- `_CommandPhase`：`idle / starting / listening / processing / paused /
  error / sending / waiting / playing`
- `_HandsFreeCue`：`sent / replyArrived / needsRepeat / ignored / paused /
  transcriptionFailed / microphoneFailed / stepFailed`
- `AssistantAvatarReactionType`：`skip / cancel / stop / send / error /
  replyArrived / needsRepeat / retry / rerecord / modeSwitch`

当前需要明确边界的：

- **「正在识别语音」**：可由 `transcribing` 表达，但「本地识别还是后端识别」
  客户端未必能区分，不要假装知道。
- **「正在寻找后端 Agent」**：当前没有独立的路由状态事件；只能用 `progress`
  或「正在理解/处理中」表达。若要做成独立动画阶段，需要服务端补阶段事件。
- **「Agent 正在思考 vs 执行工具」**：可以区分：没有 running step 是思考，
  有 running step 是执行工具；工具类别来自 `ReplyAction`，具体工具名/参数
  当前不在页面状态里。
- **「Agent 正在回复」**：`text` 流式增长且 `!textComplete` 时是回复；正文
  完成、TTS 准备中是 `preparingSpeech`；真正播放中是 `speaking`。
- **「发送中 vs 等待回复」**：`_busy` / `ReplyPlaybackStage.sending` 是发送中；
  已提交但无正文/步骤是等待回复。

## 6. 状态契约与无障碍

### 6.1 每个状态的语义字段

视觉动画不能成为唯一信息来源。每个状态除视觉字段外，还应提供：

```text
semanticLabel
liveRegionLabel
actionHint
```

示例：

```text
visualLabel：正在执行工具
liveRegionLabel：正在查看文件
actionHint：可按停止按钮中止当前任务
```

规则：

- `Semantics` 只读出一条主状态，不连续播报光晕、波形和外圈状态动效变化。
- `inputLevel`、粒子、滑动圆点和耗时数字不进入 live region。
- 需要确认、错误、发送失败必须进入 live region。
- 「正在思考」和「正在思考 12 秒」不要被重复读两次；耗时独立展示。
- 停止、跳过、重试、继续必须有明确 tooltip 和键盘焦点。
- 状态不能只依靠颜色区分；深浅主题、高对比模式都要保持可辨识。
- 2.0 字号、320dp 窄屏和横屏布局下，角色不能挤掉主文案与关键操作。

### 6.2 状态来源与回退核对表

落地前逐项确认「真实来源 / 可用条件 / 失效条件 / 回退状态」：

| 视觉状态 | 真实来源 | 可用条件 | 失效或过期条件 | 回退 |
|---|---|---|---|---|
| `unavailable` | 无语音端点、权限拒绝、`voiceActivation == null` | 不可开麦 | 权限恢复或端点可用 | `idle` |
| `idle` | 端点可用且未开始监听 | 前台且可操作 | 开始听或切文本形态 | `listening` / `textMode` |
| `connecting` | `VoiceActivationPhase.starting/enrolling` | 正在开麦或声纹录入 | 启动失败或超时 | `error` / `unavailable` |
| `listening` | `VoiceActivationPhase.listening/recording` | 麦克风活跃 | 暂停、收句或权限丢失 | `paused` / `transcribing` / `unavailable` |
| `transcribing` | `VoiceActivationPhase.transcribing`、`pendingToken` | 已收句且等待识别 | 转写失败或结果过期 | `error` / `awaitingUser` |
| `understanding` | `_decideBusy`、`_editBusy`、`review` | 正在解析或改写 | 解析失败或结果过期 | `error` / `awaitingUser` |
| `awaitingUser` | 待确认、待选择、未解决决策、重说指令 | 需要用户决定 | 用户确认/取消/超时 | `sending` / `idle` / `error` |
| `sending` | `_busy`、`ReplyPlaybackStage.sending` | 提交请求在途 | 成功受理或失败 | `waiting` / `error` |
| `waiting` | 已提交但无正文/步骤、`ReplyPlaybackStage.waiting` | 等待回复 | 开始输出或超时 | `thinking` / `error` |
| `thinking` | `_currentReply.loading` 且无 running step | 已受理、无工具步骤 | 出现工具步骤或正文 | `tooling` / `replying` |
| `tooling` | `_currentReply.steps` 有 running step | 有正在执行的工具 | 步骤完成、失败或正文开始 | `thinking` / `replying` |
| `replying` | `_currentReply.text` 流式增长且未完成 | 正在生成正文 | 正文完成或失败 | `preparingSpeech` / `error` |
| `preparingSpeech` | 正文完成、`AssistantTtsState.preparing` | 等待语音合成 | 音频可播、不可用或失败 | `speaking` / `idle` / `error` |
| `speaking` | `_isReplyPlaying`、`ReplyPlaybackStage.playing` | 正在播放语音 | 播完、打断、静音或播放异常 | `listening` / `paused` / `error` |
| `paused` | `ContinuousVoicePhase.paused`、空闲暂停 | 用户暂停或超时 | 继续监听或用户离开 | `listening` / `idle` |
| `error` | 阶段 error、`HintKind.error`、请求失败或超时 | 需要用户处理 | 用户重试、重说或取消 | 对应恢复状态 |

### 6.3 状态转场核对表

| 转场 | 触发 | 动效 | reducedMotion |
|---|---|---|---|
| `unavailable → connecting` | 用户开麦且权限可用 | 外环收拢、气泡充气，左上出现麦克风徽记 + 脉冲 | 直接切到静态连接态 |
| `connecting → listening` | 麦克风就绪 | 光晕淡入、外环展开，麦克风徽记淡出 | 静态听态 |
| `listening → transcribing` | 静音收句 | 前景星环扫描弧扫过并淡出，不遮脸 | 静态识别态 |
| `transcribing → understanding` | 转写返回 | 眼睛向右上看、思考嘴，扫描弧淡出 | 静态理解态 |
| `understanding → awaitingUser` | 待确认/选择/重说 | 角色停住，外圈左上角出现问号 | 静态待确认态 |
| `awaitingUser → sending` | 用户确认 | 问号清除，切到眼睛向右上看 + 思考嘴 | 直接切换 |
| `sending → waiting` | 请求受理 | 气泡与 Agent 右侧的星环三个小点闪动等待 | 静态等待态 |
| `waiting → thinking` | 开始处理 | 三点等待淡出，品牌青滑动圆点出发 | 静态思考态 |
| `thinking → tooling` | 出现 running step | 暖橙滑动圆点沿同一前景弧出发，不堆节点 | 静态工具态 |
| `tooling → replying` | 首个正文增量 | 滑动圆点淡出，外圈出现信息流 | 静态回复态 |
| `replying → preparingSpeech` | 正文完成 | 信息流停止，左上出现喇叭徽记 + 声波 | 静态准备态 |
| `preparingSpeech → speaking` | 音频开始 | 加载点收起，嘴巴开始开合，喇叭声波随播报脉冲 | 静态播报态 |
| `speaking → listening` | 播完或用户打断 | 喇叭淡出，外环回弹 | 直接切换 |
| `turn 完成 → turnCompleted` | 本轮完成信号 | 外圈左上角对勾徽记有限出现/脉冲一次 | 静态显示徽记 |
| `any → error` | 失败事件 | 下垂眼 + 错误外环 + `!` 徽记 | 静态错误态 |

### 6.4 环境适配：深色主题 / 320dp 窄屏 / 2.0 大字号

通用约束：

- 主状态文案优先级高于角色表演；任何环境下不能裁切主文案或关键操作。
- 头像视觉尺寸不随系统字号放大；窄屏或 2.0 字号时主区头像可从 180dp 降到
  144/96dp，为文案让出空间。
- 停止、跳过、静音、继续、详情等关键操作始终保持 48dp 可点击区域；空间
  不足时换行或收进「更多」，不能缩小触控目标。
- 深色主题不使用浅色主题的 `#E0F9FE` 直接当大面积底色；改用深色 surface、
  主题描边和高对比浅青，错误/确认同时有图标或文字，不能只靠颜色。
- 窄屏下隐藏非必要装饰（外圈次要节点、外圈光晕、次要说明），保留状态环、
  当前节点/问号/对勾和主文案；Agent 角标在 48dp 以下隐藏；turn 完成对勾
  徽记缩小但不遮挡脸部。
- 2.0 字号下主状态最多换行 3 行，次要操作可收进菜单；耗时与细节仍可通过
  展开入口访问，不进入 live region 重复播报。
- 横屏/双栏布局仍遵守同一规则：角色区不被压缩到小于 64dp，控制区不被
  文案挤出屏幕。

| 状态组 | 深色主题 | 320dp 窄屏 | 2.0 字号 |
|---|---|---|---|
| `idle` / `connecting` / `listening` | 浅气泡 + 深色五官，外圈单独用中高对比青色；光晕降亮度 | 头像 72dp；外环不超出安全区 | 头像不放大；主文案换行，控制坞换行 |
| `transcribing` / `understanding` | 扫描线与节点用高对比浅青 | 扫描线缩短，空心节点最多 3 个 | 隐藏次要节点说明，保留「正在识别/处理」 |
| `awaitingUser` | 确认卡用 error/暖色容器 + 文字 | 确认卡占满可用宽度，按钮纵向排列 | 选项可滚动，主按钮不被挤出 |
| `sending` / `waiting` / `thinking` / `tooling` | 普通节点用浅青，工具节点用暖橙，错误点用 errorContainer | 只显示当前工具步骤，隐藏多余节点 | 步骤名称换行；耗时独立展示，不重复读屏 |
| `replying` / `preparingSpeech` / `speaking` | 正文与播报态用 surfaceContainer；嘴形/外环降亮度 | 信息流缩为少量流动点；预览限制行数；控制坞合并/换行 | 正文可滚动；停止/跳过仍保持 48dp |
| `paused` | 降饱和但不低于 4.5:1 对比度 | 隐藏装饰尾巴，保留继续按钮 | 「已暂停」完整显示，不被角标遮挡 |
| `error` | errorContainer + onErrorContainer，配图标/文案 | 错误文案最多 3 行，重试/重说按钮换行 | 重试/重说可见，不因字号被裁切 |
| `historyReview` / `muted` / `textMode` | 徽记使用中性 surface，不抢主色 | 徽记缩为图标；文本模式只保留顶栏小徽章 | 徽记不随字号放大；tooltip 仍可访问 |
| `turnCompleted` | 外圈对勾徽记用高对比浅青，不依赖浅底 | 徽记缩到 20dp，放外圈左上角不遮脸 | 徽记不随字号放大，仍保留文字说明 |

## 7. 实施优先级

### P0：必须先补

1. 正交状态源与视觉主状态的关系。
2. 每个状态的停止/取消/重试/恢复契约。
3. 状态过期和异常回退。
4. 语音打断、播报失败、权限拒绝流程。
5. 无障碍主状态与 live region。

### P1：强烈建议补（规格已补齐，待实现）

1. 听取/转写/理解/工具/回复/播报的统一视觉语法。
2. 工具执行步骤和风险确认层级。
3. Agent 身份角标规范（§2.8）。
4. 首次使用和隐私说明（§4.4）。
5. 深色主题、窄屏、大字号状态表现（§6.4）。

### P2：后续精修

1. 细化眼睛、尾巴、嘴型的动作库。
2. 外圈节点的工具类型图标。
3. 播报进度和长回复摘要。
4. 角色的有限动作反应和 golden 视觉测试。

## 8. 实现顺序建议

1. 先落一个纯函数 `AssistantPresence` 解析器，把现有状态源映射到
   `stage + flags + label + detail + level + elapsed + runningAction`，用表驱动
   测试穷举组合。
2. `AssistantAvatar` 保留兼容入口，内部先完成小尺寸角色徽章和大尺寸气泡团子
   两套绘制，再逐阶段补状态表演；外圈用独立的前/后景绘制层承载倾斜椭圆环、
   空心/实心节点、问号/对勾/错误徽记与信息流，前景层必须在气泡和尾巴之上；
   小尺寸只画简化环；对勾只接 `turnCompleted`，不常驻本体。
3. 先覆盖 `idle / listening / thinking / tooling / replying / speaking / error`
   七个高频阶段，再补 `awaitingUser / paused / preparingSpeech` 与修饰位。
4. 所有新增状态必须补减少动效、窄屏/大字号和语义播报测试；不引入无限循环
   动画，不改变既有 key、按钮与触控尺寸。

## 9. 关联文档

- [气泡勾勾形象原型](../prototypes/assistant-persona/index.html)
- [免手快速对话页与输入动作协议](hands-free-quick-chat.md)
- [平台样式层](platform-style.md)
- [语音连续交互与决策](voice-interaction-decision.md)
