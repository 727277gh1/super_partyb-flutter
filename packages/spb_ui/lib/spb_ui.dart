/// 通用组件库（无业务语义）
///
/// 公共 API 出口：本文件是本包唯一允许被外部 import 的入口，
/// `lib/src/` 下的实现细节不对外暴露。
///
/// ## 收录标准
///
/// 只放**在 `spb_features` 里出现过 ≥ 2 份重复**的无业务语义组件。单份使用的
/// 私有组件留在页面自己文件里——搬进公共库只是换个地方放，不是去重，反而让
/// 「谁在用这个组件」变得难以追查。
///
/// 当前收录：
///   errorBanner     —— 错误提示条（登录页 / 同步页各一份，仅测试 key 不同）
///   hintLine        —— 内联提示行 + 其数据对象 Hint（悬浮输入窗 / 快速提交页逐字节重复）
///   sectionTitle    —— 小节标题（设置页 / 工作详情页各一份，样式不同故可传参）
///   copyIconButton  —— 复制到剪贴板（用户气泡 / 助手气泡各一份）
///   emptyState      —— 空状态（对话页 / 对话列表页 / 搜索页各一份，样式互不相同）
///   errorState      —— 整页错误 + 重试（对话列表页 / 搜索页各一份，逐字段相同）
///   highlightedText —— 搜索命中高亮（搜索页 / 对话内搜索各一份，逐字段相同）
///   spbLogo         —— 品牌标志（登录页首屏；资源随本包分发，避免两端各存一份）
///   spbSpinner      —— 忙碌指示器（全仓 80+ 处转圈；减少动效时退化为静态图标）
///   spbSkeleton     —— 已知布局的加载占位（含 `SpbSkeletonList` 列表形状）
///   spbShimmer     —— 脉动表面（循环动画的唯一判据收在组件内）
///   spbGradientOrb —— 渐变圆球 / 单屏 hero 光晕（代码绘制的插画位）
///   spbEntrance    —— 列表错峰入场（淡入 + 轻微上移）
/// spbFadeIn —— 块级内容切换的一次性淡入（**不可用于对话页行根**）
///   spbImageFade   —— 图片首帧解码完成时的淡入（`Image.frameBuilder` 的包装）
///   spbTypingDots  —— 三点脉动指示（「还在生成」，与 token 流无关）
///   spbSurface      —— 表面层级（card / nested / overlay 的底色 + 阴影 + 描边）
///   spbGlassSurface —— 玻璃表面（浮层按档位启用背景模糊，降档回退不透明）
///   spbPressable    —— hover / 焦点 / 按下反馈（所有可点表面共用一套底色与焦点环）
///   spbAppShell / spbSidebar —— 桌面壳：常驻侧栏 + 内容区（窄窗折叠成图标窄轨）
///   showSpbConfirmDialog —— 平台自适应的确认弹窗（iOS/macOS 走 Cupertino 弹窗）
///   spbMobileShell / spbDrawerButton —— 移动壳：手势抽屉 + 汉堡按钮（复用桌面侧栏的目的地表）
///   spbListDetailLayout —— 列表 + 详情两栏（宽并排 / 窄单栏，列表宽度可拖）
///   spbResizeHandle —— 分隔线拖拽手柄（面板宽度调整，只报告位移）
///   spbRefreshIndicator —— 下拉刷新（仅移动端；桌面端原样返回 child）
///   spbScrollBehavior —— 平台滚动行为（桌面鼠标拖拽 + 常驻可拖滚动条）
///   showSpbContextMenu —— 上下文菜单（桌面右键 / 移动端长按，定位与条目样式收口）
///   spbSpringScale  —— 弹簧驱动的缩放（可打断、携带速度，按下/松开的原生手感）
///   spbSharedAxisSwitch —— 内容切换的进入过渡（淡入 + 横向轻滑，不重建子树）
///   spbStatusPill   —— 状态标签胶囊 / 计数徽标（6 处手写胶囊的语气与内边距收敛）
///   spbLetterAvatar —— 首字母头像（列表行辨识度；零网络零资产，颜色取容器角色）
///   spbHaptics      —— 触感反馈唯一入口（桌面端 no-op，测试可替换 sink）
/// spbOverlayAnimationStyle —— 弹层（弹出菜单）打开动画样式（时长/曲线收口）
///
/// ## 与 `spb_design` 的分工
///
/// `spb_design` 是**令牌**（颜色/间距/圆角/时长，不含 Widget）；
/// `spb_ui` 是**组件**（由令牌拼装而成）。故本包依赖 `spb_design`，反之不然。
library;

export 'src/copy_icon_button.dart';
export 'src/empty_state.dart';
export 'src/error_banner.dart';
export 'src/error_state.dart';
export 'src/hint_line.dart';
export 'src/highlighted_text.dart';
export 'src/section_title.dart';
export 'src/spb_card.dart';
export 'src/spb_collapsible.dart';
export 'src/spb_expansion_tile.dart';
export 'src/spb_content_frame.dart';
export 'src/spb_entrance.dart';
export 'src/spb_fade_in.dart';
export 'src/spb_glass_surface.dart';
export 'src/spb_image_fade.dart';
export 'src/spb_haptics.dart';
export 'src/spb_list_row.dart';
export 'src/spb_overlay.dart';
export 'src/spb_letter_avatar.dart';
export 'src/spb_logo.dart';
export 'src/spb_pressable.dart';
export 'src/spb_app_shell.dart';
export 'src/spb_sidebar.dart';
export 'src/spb_mobile_shell.dart';
export 'src/spb_list_detail_layout.dart';
export 'src/spb_resize_handle.dart';
export 'src/spb_refresh_indicator.dart';
export 'src/spb_scroll_behavior.dart';
export 'src/spb_context_menu.dart';
export 'src/spb_dialogs.dart';
export 'src/spb_section.dart';
export 'src/spb_shared_axis_switch.dart';
export 'src/spb_shimmer.dart';
export 'src/spb_gradient_orb.dart';
export 'src/spb_skeleton.dart';
export 'src/spb_spring_scale.dart';
export 'src/spb_status_pill.dart';
export 'src/spb_spinner.dart';
export 'src/spb_surface.dart';
export 'src/spb_typing_dots.dart';
export 'src/vertical_list_focus.dart';
