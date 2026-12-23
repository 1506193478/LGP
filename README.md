# LGP

全新多格式 iOS 播放器，与 LU 完全独立。iOS 16.0 优先，Flutter，
液态玻璃用自绘组件 `liquid_glass_widgets 1.22.0`（不依赖系统 Liquid Glass）。
显示名 LGP，bundle id `com.clara.lgp`，pubspec name `lgp`。

明确不做：飞牛（fnOS）、Jellyfin、AI 修复入口。

## 第一批已真接通

（第二批 Emby 全链路见下节。）

- **液态玻璃双材质**：玻璃开 = 蓝灰玻璃，关 = 同布局实色蓝灰，绝无 Pv 白卡；
  深/浅模式；设置总开关持久化。海报/详情沉浸，玻璃在胶囊/搜索/按钮/底卡/弹层。
- **五项底部胶囊**：首页（继续观看 + 分类海报行）/ 发现（本地分类浏览 +
  在我的源里搜）/ 资源 / 直播（真实频道列表）/ 设置。
- **资源页**：两列源卡、当前使用蓝描边、右上液态工具胶囊
  （筛选/搜索源/添加/多选批量/全部测速）、`···` 面板四项
  （设为当前资源/重新检测/编辑/删除）全部真实逻辑。
- **智能识别导入**：粘贴链接/文本按内容判断 db / TVBox / 直播 / Emby /
  网页 / 直链并路由。
- **db 片库真导入**：选文件或填下载链接，只读打开 SQLite `videos` 表，
  识别统计（总数/分类计数/多集数/最大集数）→ 确认页 → 导入；
  同名再导入按 `vod_id` 差异合并。分类浏览、标题搜索、详情选集
  （`name$url#...`，100+ 集分组）全通。
- **M3U/TXT 直播真导入**：URL / 本地文件 / 粘贴文本，分组频道，点播直播流。
- **TVBox 配置真导入**：URL / 粘贴 JSON，解析 sites/lives/parses 生成源卡，
  lives 链接顺带拉取成直播源；粘贴单个/多个站点同样存档。
- **统一源模型与持久化**：`SourceRecord`（类型/名称/来源方式/自动更新/
  上次检测/延迟/启用/当前使用）；历史/收藏/进度与源数据分离存储，
  源更新合并永不丢记录。
- **全局搜索**：db 片库 + 直播频道 + TVBox 站点名真实本地搜索，标注来源；
  第二批起 Emby 一并参与（见下）。
- **详情页**：沉浸背景、简介、收藏持久化、选集网格、继续播放进度。

## 播放器（多资源解析 + 四内核）

统一 `PlayRequest`（url/headers/title/episode/sourceId/subtitleUrls/
isLive/startPosition），所有源产出同一请求进同一播放器，换源/换集/换内核
不丢进度。解析层：扩展名 + Content-Type 格式识别、TVBox `name$url` 与
`$$$` 多线路、M3U 直播流；需要 parse 的网页地址明确标注待接解析器，
不假装能播。失败展示真实错误 + 重试/换内核/换线；黑屏（10 秒无画面）
检测按兜底顺序自动切换并提示。

| 内核 | 状态 | 集成方式 | 说明 |
|---|---|---|---|
| MPV | ✅ 真接 | media_kit/libmpv（与 LU 同 git 版本，MIT） | 格式最广：HLS/MP4/MOV/MKV/TS/FLV/WebM/音频、请求头透传、PGS/ASS 内封字幕、多音轨、硬解开关（hwdec） |
| AVPlayer | ✅ 真接 | 原生 platform view（`ios/Runner/AppDelegate.swift`） | Apple 原生 HDR/杜比视界、请求头透传、系统音轨/字幕选择；格式限 HLS/MP4/MOV 等系统支持 |
| MDK | ⏳ 待接通 | libmdk / fvp 插件 | 离线无插件/原生库、VM 无 Xcode 无法验证，卡点见 docs/kernels.md |
| KSPlayer | ⏳ 待接通 | Swift 库 + platform channel | 同上，且 LGPL-3.0 分发方式待确认，见 docs/kernels.md |

内核面板说明文案与 Clara 截图一致；设置里有默认内核（持久化）与
自动兜底开关，兜底顺序默认 MPV → AVPlayer。
控制：播放/暂停、进度拖动、倍速、选集切换、音轨/字幕面板、
音量/亮度手势指示、锁定、返回、进入方向设置。
亮度手势调画面遮罩（可按资源记住），不改系统亮度。

包体积/许可证：media_kit 为 MIT，原生 libmpv 体积较大（数十 MB 级，
与 LU 同方案）；AVPlayer 为系统框架零体积。MDK/KSPlayer 集成方式、
许可证（KSPlayer LGPL-3.0）与卡点详见 [docs/kernels.md](docs/kernels.md)。

## 第二批已真接通：Emby 全链路

- **添加/编辑**：服务器地址 + 路径 + HTTPS 开关 + 端口可空，支持反代拼法
  （代理地址 + 路径 `/<原域名>`）；测试连接（`System/Info/Public`，
  自动探测根路径与 `/emby` 前缀）；用户名/密码登录
  （`AuthenticateByName`）；Quick Connect 发起/轮询/换会话（服务器未开启
  时明确提示）；多服务器并存，设为当前/重新检测（延迟+服务器名/版本）/
  编辑/删除四项全真。密码与 token 只进 iOS Keychain
  （flutter_secure_storage），不进 `sources.json`、不进日志；删除源同步
  清理 Keychain。自签证书选项默认关，开启有风险提示。
- **媒体库浏览**：Views 列表按 CollectionType 与名称检索分
  电影/剧集/直播/音乐/电台/有声书（电台靠名称含电台/广播/radio/FM），
  服务器没有的库不显示入口；海报网格分页、排序（名称/最新/年份/评分）、
  筛选（未看/收藏）；详情简介/演员/评分/时长/媒体徽章（透明徽章文案：
  WEB-DL/4K/杜比视界/Atmos/声道）；季/集、专辑曲目、直播频道；
  继续观看（Resume）、下一集（NextUp）；收藏/已看真同步回服务器。
- **播放协商**：`PlaybackInfo` 协商，优先服务器返回的 DirectStreamUrl，
  否则 Static 直链带 MediaSourceId/PlaySessionId；转码 HLS 作兜底；
  播放请求头与 API 一致（X-Emby-Authorization/X-Emby-Token/UA）；
  直链失败→转码、硬解黑屏→软解→转码，保留进度；外挂字幕按优先字幕
  设置挑选，音轨/字幕/版本可在详情页选；进度上报
  Sessions/Playing、Progress、Stopped；选集逐集重新协商。
- **首页与搜索**：当前源为 Emby 时首页显示该服务器继续观看/下一集/
  各库最新行；搜索参与 Emby（聚合搜索选 Emby 时只搜全部 Emby 服务器，
  选 TVBox·Py 时不搜 Emby，未开聚合时全局含 Emby），结果标注服务器名。
- **错误人话**：连不上/401/403/404/证书/超时/服务器错误/非 Emby 响应
  （含反代路径拼法提示）分别提示；token 过期自动用 Keychain 里的密码
  重登一次再重试。

## 第三批已真接通：WebDAV 挂载 + TMDB 刮削/发现

- **WebDAV 添加/编辑**：地址 + 路径 + 端口可空 + HTTPS、用户名/密码
  （只进 Keychain，不明文落盘；编辑密码留空不改）；测试连接走
  PROPFIND Depth 0/1；自签证书默认关带风险提示；多挂载并存，资源卡
  显示延迟与根目录文件数，···四项（设为当前/重新检测/编辑/删除）全真，
  删除同步清 Keychain。智能识别粘贴 WebDAV 地址自动路由到表单。
  FTP 已自实现接通（见 C 组）；SFTP 缺 SSH 依赖明确标注未接通。
- **目录浏览**：文件夹/视频/音频/字幕/图片识别、面包屑、名称/大小/
  修改时间排序、搜索当前挂载（当前目录）、封面网格（无海报用文件名
  排版卡 + 透明徽章，刮削后换 TMDB 海报）。
- **播放**：PlayRequest 带 Basic Authorization 与 UA（Range 由内核
  处理）、同目录同名/同集外挂字幕（srt/ass）自动挂载、选集为同目录
  同剧集文件排序、每集重新匹配字幕；历史/收藏/进度与源分离，
  继续观看按 href 定位找回文件详情。
- **文件名解析**：片名/年份/季集（S01E02、第02集、EP02、[1080p]、
  WEB-DL、x265 等中英文噪音剥离）+ 媒体徽章提取，单测覆盖。
- **TMDB 真请求**：设置里接口地址/API Key（只进 Keychain，由 Clara
  自己填）/API 代理/图片代理（填域名自动补 /3、/t/p，完整路径原样）、
  资料语言/地区生效；发现页热门/电影/剧集/搜索，无 Key 明确引导去
  设置填 Key；首页 TMDB 数据开关真生效（开=首页 TMDB 推荐，点条目在
  我的源里搜 db/Emby/直播并列 TVBox 可搜索站点数，找到出片源卡、
  没找到明确提示；关=源首页）。
- **刮削**：WebDAV 文件与 db 条目详情接刮削，开关关或无 Key 完全不
  请求；置信度逻辑（片名完全匹配 +0.72、年份一致 +0.22、类型提示、
  可靠 = ≥0.82 且领先第二名 ≥0.08）可靠才覆盖海报/背景/简介/演员，
  不确定保留源信息并显示置信度；结果与海报剧照缓存落盘、缓存大小/
  清除真通、连载剧缓存 7 天过期自动重新拉详情、详情页手动重新刮削。
  海报视频来源/视频预览优先已接通（见 E 组）。
- **错误人话**：WebDAV 401/403/404/405/超时/证书、TMDB Key 无效/
  代理不通/限流分别提示；全部 mock HTTP 测试。

## A 组已真接通：TVBox CMS + parse 解析层 + Kazumi 规则

- **CMS 站点真浏览**：资源卡点进站点列表（类型标注 cms/js/py/php/jar、
  站点启停、解析器列表、spider jar 说明），CMS 站点进浏览页：
  type1 JSON（ac=list/detail、t 分类、pg 分页、wd 搜索、ids 详情）
  与 type0 XML（rss/list/video + dd flag 线路名）都通；分类 chips、
  站内搜索、加载更多、详情多线路选集（vod_play_from $$$ / name$url#）
  产出 PlayRequest，收藏/历史/进度与源分离。
- **聚合搜索真参与**：聚合范围 TVBox·Py（及未开聚合的全局搜索）并行搜
  全部启用中可搜索 CMS 站点与启用中 Kazumi 规则，结果标注站点/规则，
  点进对应详情；聚合 Emby 时不搜 TVBox。单站失败/超时不拖垮整体。
- **parse 解析层**：配置 parses 全量存档（旧版只存数量的需重新导入补齐，
  UI 有说明）；type0/type1 JSON 解析接口真调用（解析地址+网页地址 →
  JSON 取 url/header(s)，兼容 data.url/headers 字符串/纯文本直链），
  网页地址播放前先解析，适配线路名（ext.flag）的解析器优先、失败依次
  换、全部失败明确提示换解析器/换线路；详情页与播放器内都有解析器
  选择 UI。type2/3/4 聚合/嗅探/超级解析依赖 Android WebView 嗅探，
  本批标注未接，不假装可用。
- **spider jar**：jar 是 Android 字节码，iOS 不能运行，UI 明确说明需换
  JS 版站点或 CMS 接口；站点按 cms/js/py/php/jar/远程识别标注，
  JS/Py/PHP 站点点进即拉取代码进代码源引擎（见 B 组），jar/远程站点标注原因。
- **Kazumi 规则引擎**：规则仓库 index.json（逐条拉规则文件，单条失败
  跳过计数）与单条规则 URL/粘贴导入、智能识别粘贴规则；规则模型兼容
  name/version/baseURL/searchURL(@keyword)/searchList/searchName/
  searchResult/chapterRoads/chapterResult/userAgent/referer/
  muliSources/useWebview，未知字段原样保留；XPath（相对节点语义）、
  正则、JSONPath 子集（API 型规则）三路提取；搜索真通、详情多线路
  选集、播放页提取 m3u8/mp4 等直链（含 \/ 转义、iframe 跟随一层），
  提不到明确报错可换线；规则启停（影响聚合搜索）、按 originUrl 更新
  重新拉取（粘贴导入无更新地址明确说明）、同名再导入更新本体保留
  启停；资源卡点进规则列表，点规则进规则搜索页。需 WebView 嗅探且
  页面无直链的规则本批说明原因。全部 mock HTTP 单测（假 HTML/JSON）。
## B 组已真接通：JS 代码源 + Py/PHP 兼容层 + 组件引擎

- **JS 代码源**：iOS 原生 JavaScriptCore 沙盒
  （`ios/Runner/JsSandbox.swift`，每会话独立 JSContext、无文件系统），
  Dart 网络桥 `request(url,options)`（同步，headers/POST/formData/
  withHeaders）与 `req()`（Promise）、存储桥
  `getStorage/setStorage/deleteStorage`（落盘源 config，更新不丢）、
  console 日志收集、异常隔离、超时废弃会话。JSC 无公开执行中断 API，
  死循环线程无法强制杀死，超时后重开源建新会话（App 不受影响）。
  支持 drpy rule（class_name/class_url/class_parse、一级/二级/搜索/
  推荐五段选择器、lazy js:/函数、选择器子集 tag/.class/#id/[attr]/
  后代/子代/:eq/:lt/:gt + &&Text/&&href 等提取）与 TVBox JS spider
  （`__jsEvalReturn` 或 homeContent 等全局函数，可 async）。
  不支持：ESM import、drpy filter/预处理/hostJs、二级/推荐为 js:
  字符串——命中明确报错。导入 URL/文件/粘贴 → 资源卡 → 分类/搜索/
  详情选集 → play 解析出 PlayRequest；URL 源检测时自动更新代码。
- **Py 兼容层**：纯 Dart 子集解释器。TVBox Spider 模板
  （init/homeContent/categoryContent/searchContent/detailContent/
  playerContent 返回 dict）、requests.get/post 与 self.fetch/post
  网络桥、re（findall/finditer/search/match/sub/split/compile）、
  json/base64/hashlib.md5/urllib.parse、推导式/f-string/lambda/
  try-except 等常用语法。不支持 BeautifulSoup/lxml/pyquery、async/
  yield、文件读写、eval——明确报错带行号。
- **PHP 兼容层**：纯 Dart 子集解释器。Spider 类模板与顶层
  `$api`/echo json 模板（按操作注入 $_GET：ac/t/pg/wd/ids/flag/id）、
  file_get_contents/curl_* 网络桥、preg_match/preg_match_all/
  preg_replace、json_encode/decode、md5 等常用函数。
  不支持 namespace/trait/heredoc/引用/include 外部文件（spider
  基类 include 忽略）——明确报错。
- **组件引擎**：内置豆瓣 16 / TMDB 8 / Bangumi 5 / 蜜柑 4 数据源
  清单，仓库与单个数据源启停真生效。TMDB 复用 tmdb.dart 真请求
  （无 Key 明确提示）；豆瓣走公开网页 JSON 接口不内置 Key；
  Bangumi 走 api.bgm.tv 公开只读接口；蜜柑走 RSS（番剧/字幕组
  需填 ID）。CapyPlayer/Forward 组件地址/文件导入解析
  WidgetMetadata（modules/params/search），数据源函数在 JS 沙盒
  执行（Widget.http/storage/tmdb 桥，TMDB 用设置里的 Key 不暴露
  给 JS），条目 type=url 可播、其余走在我的源里搜。
  自定义页面新建/编辑/删除（选内置数据源+导入组件模块），
  首页换源弹窗（我的资源/内置组件/自定义组件）切换后首页渲染
  对应数据源行。
## C 组已真接通：HTML/window.fm + 本地导入 + FTP

- **HTML 网页源**：原生 WKWebView platform view
  （`ios/Runner/NativeBridge.swift`，iOS 16 API 人工核对），沙箱打开
  （nonPersistent 数据存储，Cookie/缓存/localStorage 关掉即清，页面顶部
  有沙箱提示）；注入 JS 提供 `window.fm` 桥（play/openVideo/req 等，
  播放请求归一为 PlayRequest 直接进播放器），同时 hook
  fetch/XHR/`<video>` src/PerformanceObserver 嗅探 m3u8/mp4，
  原生导航拦截也回传候选；嗅探列表（右上雷达角标）点播，作选集切换
  不丢请求头。网页源 CRUD：添加/编辑表单（地址/UA/嗅探开关）、
  资源卡点进浏览器、···四项（设为当前/重新检测/编辑/删除）全真。
- **本地导入**：多选文件按扩展名+内容识别路由
  （py/php/js/TVBox/直播/db/html/json/视频/音频/字幕/图片/ZIP），
  副本落应用文档目录重启不丢；直播文件直接导入频道；
  文件夹递归挂载（原生 UIDocumentPicker + 安全书签持久化，
  重启恢复 security-scoped 访问，浏览实时重扫）；
  ZIP 安全解压入库（防 zip slip 整包拒绝、限条目/体积），
  识别 TVBox 本地包（站点直接导入）/drpy-node DS 包/PHP 源包；
  本地视频封面网格、播放、同目录字幕自动挂载、同剧选集、TMDB 刮削。
  代码源（py/js/php）直接进引擎入库可运行；ZIP 包内代码源同样入库。
- **FTP**：`dart:io` Socket 自实现（USER/PASS、TYPE I、EPSV/PASV、
  FEAT 探测 MLSD 回退 LIST、SIZE、REST、RETR），目录浏览（面包屑）、
  递归搜索、封面网格、TMDB 刮削；播放走本机回环 HTTP 代理
  （随机 token 路径、Range→REST、密码不进 URL），字幕 RETR 下载
  缓存后挂载；密码只进 Keychain，编辑留空不改，删除清 Keychain。
  FTP 明文协议风险在表单明示。
- **SFTP 卡点**：跑在 SSH 传输层之上，需要密钥交换/主机密钥校验/
  加密套件/SFTP 子系统整套实现，离线无可用 SSH 依赖，自研加密
  不可靠，故明确标注未接通：可探测端口/SSH banner（非登录）、
  存草稿（密码进 Keychain），替代方案 WebDAV/FTP 挂载同一台服务器。
## E 组已真接通：设置剩余清零 + 构建就绪

- **海报视频/视频预览优先**：TMDB `videos` 接口挑官方 Trailer
  （中文无预告补拉英文），详情背景/首页轮播当前页静音自动播放
  （原生 WKWebView 嵌入，加载成功才淡入，失败/超时保留海报）；
  Bilibili 按片名搜预告（公开搜索接口 + 官方嵌入播放器），
  搜不到/失败自动回退 TMDB。关「视频预览优先」不发任何请求。
- **自适应颜色**：纯 Dart 像素采样取海报主色（跳过黑白灰），
  首页轮播切到哪张，胶囊/按钮/选中态强调色跟随哪张；取色失败
  保留用户选的强调色。
- **语言**：简体/繁體/English 文案表，主要界面（导航、首页、
  发现、直播、搜索、设置根页、详情）切换立即生效；深层表单暂简体。
- **第二媒体界面**：收藏/追剧/历史聚合页（页签顺序跟随设置），
  按住底栏上滑、首页左边缘右滑、设置页「我的界面」卡片点按进入。
- **内核参数**：缓冲时长/磁盘缓存/渲染器/播放日志真应用——
  MPV 全项（bufferSize + libmpv 属性、磁盘超限清理、CPU 软件渲染、
  日志页查看/复制/清空），AVPlayer 缓冲时长
  （preferredForwardBufferDuration），磁盘/渲染器系统托管已标注。
- **双指滑动换集**（上滑下一集/下滑上一集，防连跳）与横滑换集；
  手势左右交换真生效。
- **详情小窗播放**：详情页点选集内嵌 16:9 小窗（暂停/关闭/放大
  全屏带进度）；设置可切全屏直达。
- **遥控器键盘**：自带键盘全拼/首字母/九宫格拼音候选
  （内置 GB2312 一级 3755 字拼音表，多音字全读音匹配），
  搜索页开启后显示，候选含片库标题，拼音搜片真通。
- **电视模式**：顶部导航 + 方向键焦点框架（导航/海报/按钮聚焦
  高亮、回车确认），手机设置里手动开启可验证；自动 = 非电视。
- **媒体徽章包**：zip/文件夹/地址导入（文件名即徽章词或
  manifest.json），离线缓存、地址包一键更新、删除释放缓存，
  效果预览与播放器徽章真切换（图标优先，其余透明文字）；
  Obsidian 为内置离线文字样式，不含第三方图标。
- **GitHub 构建就绪**：`.github/workflows/ios.yml`
  （macos-latest、Flutter 3.47.8、pub get/analyze/test/pod install、
  `flutter build ios --release --no-codesign`、未签名 IPA artifact）。
  deployment target / Podfile platform 均为 16.0，Info.plist 权限齐。

## 设置（14 张截图全量）

设置数据模型全量落盘、分组子页面（搜索与输入/组件/外观/首页与导航/
播放/弹幕源/媒体徽章/TMDB），逐项默认值与接通批次见
[docs/settings-spec.md](docs/settings-spec.md)。

## D 组已真接通：弹幕 / EPG / 下载缓存 / 画中画+后台

- **弹幕三类源**：LogVar（填地址可含 /TOKEN 前缀，match 自动匹配失败走
  search→bangumi→按集数挑集→comment）；弹弹play 开放平台（AppId +
  AppSecret 只进 Keychain，签名 base64(sha256(appId+timestamp+path+secret))，
  同链路匹配/拉取）；本机 JS 插件（粘贴/文件导入保存代码，协议
  search/matchEpisode/getDanmaku + host.fetch/log，执行走 B 组
  JavaScriptCore 沙盒）。设置页可添加/编辑/启停/删除/真实
  测试拉取。播放器弹幕层：滚动/顶部/底部轨道防重叠、开关/透明度/字号
  真生效并持久化、默认显示设置真生效、暂停冻结/拖进度同步、换集重匹配、
  面板可手动换源。XML（B 站 8 字段）/JSON（弹弹play、DPlayer）解析有单测。
- **EPG**：XMLTV 从 URL/文件导入并选择关联直播源（设置-EPG 节目单或直播页
  入口），按 tvg-id/频道名匹配；直播列表显示正在播/下一节目；频道节目单
  时间轴（正在播进度条）；已播节目 catchup 回看（M3U catchup-source
  模板支持 TiviMate `${(b)yyyyMMddHHmmss}`、{utc}/{utcend}/{duration} 等，
  源不支持或超 catchup-days 明确提示）。XMLTV 时区（+0800/无时区）有单测。
- **下载缓存**：直链流式下载 + Range 断点续传 + 暂停/继续/删除（真删文件）；
  m3u8 拉列表（主列表选最高码率）分片顺序合并为 .ts 离线播，加密分片
  （AES-128 等）明确报错；下载列表页（进度/离线播放产出 PlayRequest/
  粘贴链接新建）；下载与预载缓存大小统计与清理真删。下载请求头不落盘。
  **短剧预载**：开关开且当前集时长 < 预载上限时预读下一集前段分片，
  生成本地+远端混合 m3u8，下一集真从本地起播；清理预载真删并显示大小
  （设置页与下载页）。非 HLS/加密下一集不预载并记录原因。
- **画中画+后台**：AVPlayer 原生 PiP（AVPictureInPictureController，
  自动 inline 进入、状态回传）；播放器 PiP 按钮真接，MPV 时提示并可自动
  切 AVPlayer 保留进度后开启，AVPlayer 不支持的格式明确说明无法 PiP；
  后台/锁屏 MPNowPlayingInfoCenter + MPRemoteCommandCenter
  （播放/暂停/进度/上下集，MPV 与 AVPlayer 共用）；Info.plist 已声明
  audio 后台模式（核对无误）。Swift 人工核对 iOS 16 API，待真机验证。

## 做不到 / 明确标注（不假装完成）

- **spider jar**：Android 字节码，iOS 不能运行；需 JS 版站点或 CMS 接口，
  UI 已说明。
- **parse type2/3/4**（聚合/嗅探/超级解析）：依赖 Android WebView 嗅探
  形态未接，解析器列表标注「未接」；type0/1 JSON 解析真通。
- **MDK / KSPlayer 内核**：离线无 fvp/libmdk/KSPlayer 原生依赖，
  需联网集成 + 真机验证，KSPlayer 为 LGPL-3.0 分发需拍板；
  面板保持「待接通」标注，接入步骤见 docs/kernels.md。
- **SFTP**：离线无 SSH 依赖，自研 SSH 加密协议不安全；可探测端口/banner、
  存草稿（密码进 Keychain），替代用 WebDAV/FTP，UI 已标注。
- **JS/Py/PHP 子集边界**：ESM import、drpy filter/hostJs、Py 的
  BeautifulSoup/async、PHP namespace/include 等明确报错（见 B 组说明）；
  JavaScriptCore 无中断 API，死循环超时废弃会话无法强杀线程。
- **Kazumi**：搜索仅 GET 模板；useWebview 规则无直链时详情页可一键
  用沙箱网页嗅探打开这一集，或换线。
- **语言**：主要界面三语，深层表单暂简体，设置里已注明。
- **真机未验证**：VM 无 Xcode，Swift 原生（AVPlayer/PiP/锁屏、
  JavaScriptCore 沙盒、WKWebView 嗅探、文件夹书签、预告预览）、
  media_kit 出画、Keychain 实际读写待 CI 出包 + iOS 16 真机验证。

## 架构

`lib/` 共 57 个 Dart 文件，按域拆分：玻璃双材质（glass）、源模型与
持久化（models/store）、解析（parsers/play_request/media_name）、
播放器与内核（player_page/engines/kernel_params/mini_player）、
各源客户端与页面（emby/webdav/tvbox_cms/kazumi/code_source/js_engine/
py_php_engine/components/html_source/local_import/ftp）、
TMDB 与刮削（tmdb/bilibili/trailer_preview/adaptive_color）、
弹幕/EPG/下载（danmaku/danmaku_js_runner/epg/downloads/pip_background）、
设置与外观（settings_pages/l10n/second_media/remote_keyboard/tv_mode/
badge_pack/two_finger/playback_log）。
原生 Swift：`ios/Runner/AppDelegate.swift`（AVPlayer/PiP/锁屏/预告预览）、
`JsSandbox.swift`（JavaScriptCore 沙盒）、
`NativeBridge.swift`（WKWebView 嗅探 + 文件夹安全书签）。
文档：docs/settings-spec.md（设置逐项）、docs/kernels.md（四内核卡点）。

## 构建（GitHub Actions）

推送到 GitHub 后，Actions 里的 **iOS IPA** workflow 可手动运行
（push 到 main 也会自动跑）：macos-latest + Flutter 3.47.8，
依次 `flutter pub get` → `flutter analyze` → `flutter test` →
`pod install` → `flutter build ios --release --no-codesign`，
产物为未签名 IPA artifact `lgp-ios-ipa`（lgp-unsigned.ipa），
下载后用自己的签名方式侧载到 iOS 16 设备。
本地 VM 无 Xcode，iOS 编译以 CI 为准。

## 验证

- `flutter analyze` 零问题；`flutter test` 165 项全过（
  全部 mock/构造假数据，不使用任何真实账号/Key/服务器/播放地址）。
- 依赖冲突已清理：archive 只保留一份 4.7.1，xml/html/xpath 与
  liquid_glass_widgets 1.22.0、media_kit 同 LU git 版本离线解析成功。
- iOS deployment target 全工程 16.0（pbxproj 三处 + Podfile），
  Info.plist 权限（本地网络/相册/后台音频/ATS）齐全。

> 构建：GitHub Actions iOS IPA workflow（push main 自动触发），产物 artifact `lgp-ios-ipa`。
