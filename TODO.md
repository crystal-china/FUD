# FUD 开发计划

## 目标与边界

File Upload Download：功能单一、可独立运行和作为 shard 引用的流式文件服务。
使用 Crystal 标准库及 mime_guess，不引入 Kemal、libmagic、数据库、Redis、UI、文件管理器、自动删除或 S3 适配。
遇到具体缺口才参考其他项目，不维护通用框架 fork；移植代码前核对来源和许可证，不把 GPL/AGPL 代码直接放入 MIT 项目。

- 默认不鉴权，不要求 Cookie、CSRF、授权接口或 Nginx。Website 在统一入口自行验证登录和 CSRF。
- 配置仅通过 ENV 在启动时读取，不自行解析 .env/YAML，不增加配置热更新。
- 固定目录为 STORAGE_DIR/files 和 STORAGE_DIR/tmp，位于同一文件系统；DOWNLOAD_BASE_URL 配置公开下载地址及可选路径前缀。
- files 内的文件均可下载，不列目录；不增加符号链接、文件名正则或 ASCII 限制。
- 上传流式写临时文件，按实际字节限制后原子发布，不覆盖已有文件。调用者只管理输入 IO。
- 接受任意文件；MIME 判断委托 crystal-china/mime_guess。有扩展名就保留并只查表，查不到则 MIME 为 application/octet-stream；无扩展名才有限读取文件头，识别后选对应扩展名，仍未知则 .bin / application/octet-stream。忽略客户端 MIME，业务准入由接入方负责。
- Website 在浏览器把适用的静态图片转为有损 WebP：转换前最多 5 MiB，实际上传最多 2 MiB。FUD 的上限可配置，不写死本站规则。
- Website 保持单个回环 HTTP 发布端口。Pod 内 Nginx 授权后直接转发上传；FUD 替换 Patchy 后同时负责下载。
- Website public assets 与文档 Git 仓库共用 public 卷；PG 卷和 FUD 数据卷各自独立。Nginx 配置使用 Podman secret，无配置卷。
- 容器程序位于 /app，数据卷位于 /app/data；不要求宿主机业务目录 bind mount。.env 使用 EnvironmentFile 注入，不挂载。
- 不改线上、不自动迁移旧图片、不自动覆盖已有 task alias、不推送镜像或代码。上线前另行核对试传图片是否需要保留。

## 已完成

- [x] 统一项目、模块、shard、可执行文件及文件路径名称为 FUD/fud。
- [x] 标准库流式下载，GET/HEAD、正常 Range、条件请求基线。
- [x] ENV：HOST、PORT、STORAGE_DIR、DOWNLOAD_BASE_URL；固定公开与临时目录。
- [x] MAX_UPLOAD_SIZE 支持纯字节数和整数 K/M/G 后缀（大小写均可，按 1024 换算）；仅独立入口解析，shard 接口仍接收字节数。
- [x] 下载只配置 DOWNLOAD_BASE_URL；启动时从 URL 路径派生可选前缀，不单独配置。未设置或空白使用根路径，磁盘只公开 files 子目录，上传接口保持 /upload。
- [x] DOWNLOAD_BASE_URL 启动时使用标准库 URI.normalize 规范化完整地址，再移除尾部斜杠；未设置和空值仍返回相对路径。
- [x] 下载前缀作为可选别名，带前缀和不带前缀都可读取同一公开文件；路径解码、规范化交给标准库，不增加自定义重定向处理。
- [x] 从 Website 整理纯 Crystal 图片类型检测及测试。
- [x] MIME 映射、文件头检测及其单元测试迁移到 crystal-china/mime_guess；来源和许可证在 shard 内维护。
- [x] 上传调用 MimeGuess.guess，下载按保存的扩展名调用 MimeGuess.from_filename?；FUD 仅测试保存、清理和 HTTP 响应的一致性。
- [x] mime_guess 返回扩展名和 MIME；随机存储名保留从右向左连续已知的复合后缀，MIME 仍按最后一个后缀查询。
- [x] FUD 保存时限制扩展名最多 64 字节（含点号），超限返回 400 并清理临时文件，不截断或增加配置。
- [x] FUD::SavedFile.from_io：有界 IO.copy、失败清理、硬链接原子发布；已提交 f8bf8c6，不是仅在工作树中。
- [x] Website 浏览器有损 WebP，已用 Chromium/Firefox 验证；未实现服务端预览图。
- [x] Website 内置 Nginx + Patchy：授权、上传、静态下载已上线并成功试传。
- [x] Website public 已用命名卷，文档独立 Git 管理；Patchy bind mount 留到替换时删除。
- [x] 整理当前 TODO，删除重复及过时的过渡部署记录。

## 实施规则

用户已授权依次实施主线，每个可独立 review 的功能连同测试和 TODO 单独提交。
不将文件重命名与其内容修改混入同一个提交。不提交无关改动。
测试随实现补齐；按之前约定，功能中途不逐项运行 spec，使用类型编译，最后统一验证。
暂缓项不因列在清单内就自动实现；性能优化先给出测量证据。

## 主线：替换 Patchy

| 步骤 | 状态 | 范围及验收 |
| --- | --- | --- |
| 01 | 完成 | 整理 TODO 和当前部署约定。 |
| 02 | 完成 | 命名使用随机十六进制前缀；三层各取一个字符，最多 4096 个末级目录，按需创建。不增加 Base58 shard 或去重。 |
| 03 | 完成 | 实现分层存储，已有平铺 URL 仍能下载，不自动搬迁。 |
| 04 | 完成 | DOWNLOAD_BASE_URL 可选：设置时返回完整下载 URL，否则返回路径，不影响上传；MAX_UPLOAD_SIZE 控制实际文件上限。 |
| 05 | 完成 | POST /upload，仅接受一个 file 文件字段；成功返回 201 和 url、size、mime_type，多个文件由客户端分别请求、分别处理结果。 |
| 06 | 完成 | 只配置文件上限，请求上限固定为文件上限加 128 KiB；Content-Length 超限预拒绝，其余按实际读取量限制；LimitedBody 转发受限 peek/skip，保留缓冲快路径并统一计数。 |
| 07 | 完成 | 覆盖额外字段、损坏 multipart、epilogue 与请求总大小边界、读取/发布/响应失败后的清理及上传名额恢复；拒绝 Content-Length 未收满就断开的请求。Block 异常时中止 LimitedBody，阻止标准库 ensure 继续读取并保留原异常。 |
| 08 | 完成 | 有界上传并发，满额立即拒绝；异常/断开释放名额，下载不占上传名额。 |
| 09 | 完成 | Socket 读写空闲超时和上传总读取期限，覆盖 read/peek/skip；潜在阻塞操作逐次检查，已缓冲路径每 256 个检查点采样，接受上传前强制检查；abort 原异常与字节限额不采样。真实连接验证停发、持续滴流和写入背压。总期限仍不能打断已阻塞读取或内部持续读取 chunk 长度行，超限 1 字节后停发也可能先触发读超时。报告：~/Codex/FUD/deadline-implementation-2026-12-30/RESULTS.md。 |
| 10 | 完成 | MIME 判断委托 mime_guess，上传与下载使用同一映射；保留 nosniff，不统一设置 CSP。位图、音视频 inline，其余 attachment；任意内容均可上传，接入方负责业务允许列表。 |
| 11 | 完成 | 可配置 Cache-Control、标准库 Last-Modified/ETag/304；默认要求重验证，immutable 仅在仅存不可变文件时配置。 |
| 12 | 完成 | HEAD 不读取文件主体；单 Range 沿用标准库解析并处理 If-Range；多 Range 忽略并返回普通文件响应，缓存验证仍然有效，不维护自定义 Range parser。普通及单范围下载按声明长度发送，文件提前结束时仅靠 EOF 异常终止连接；真实 TCP 已验证截短、扩展、正常连接复用、下载中断和停读写超时后的句柄释放及后续请求，标准库回退分支不读取文件主体。报告：~/Codex/FUD/download-eof-only-2026-12-30/RESULTS.md。 |
| 13 | 完成 | SIGTERM 有期限地等待连接，超时关闭并再留一秒清理；spec 覆盖无连接退出、正常上传及部分已发送下载在宽限期内完成、停滞上传强制关闭。连续 SIGTERM/SIGINT 用实际入口独立进程验证，证据见 ~/Codex/FUD/shutdown-gaps-2026-12-30/RESULTS.md；SIGKILL/断电残留临时文件的处理见 README。 |
| 14 | 完成 | 配置只读，请求内状态独占；上传名额由 Channel 管理，连接集合用 Sync::Exclusive，不持锁传输。spec 逐字节核对并行发布的等长不同内容文件；修复并行首次创建共用目录时的 File exists 竞态。四线程上下文中 12 个请求争抢 3 个名额，连续两轮验证满额拒绝及全部名额归还。专项重复 100 轮通过，见 ~/Codex/FUD/shutdown-gaps-2026-12-30/PARALLEL_REGRESSION.md。跨线程关闭回归已覆盖；真实 TCP 验证上传读阻塞、下载写背压、自然结束/强制关闭竞态及同一 Socket 并发关闭，核对文件、名额和 Socket FD 恢复。范围及证据见 ~/Codex/FUD/parallel-shutdown-2026-12-30/RESULTS.md，不据此保证任意 Socket 操作组合均线程安全。 |
| 15 | 完成 | WORKERS 控制独立入口并行度，默认运行时 CPU 数；shard 构造不调整宿主上下文，已补测试；真实关闭实验使用 WORKERS=2/4，并核实关闭与请求处理的线程不同。 |
| 16 | 完成 | 最小启动/上传/错误/退出日志，无图片内容或敏感凭据；LOG_LEVEL 控制详细程度。 |
| 17 | 完成 | scripts/benchmark.cr 提供纯下载/20% 上传混合负载、吞吐和 p95/p99；README 记录 CPU/RSS/FD 测量方式，不宣称线上性能。 |
| 18 | 完成 | 使用 build_scripts/bin/crystal_package_image 通用 scratch 打包，不固定容器 USER；FUD 自动初始化存储目录。AMD64/ARM64 已验证缺失目录自动创建、上传下载、空命名卷及重建容器后持久化。 |
| 19 | 已发布，待实机验收 | build_scripts 固定为子模块，复用 AMD64 编译、ARM64 交叉编译及通用打包；FUD 无独立 Containerfile。双架构本地构建和 manifest 验证通过，ARM64 为 QEMU。用户已确认 GHCR 推送成功，Pi 实机拉取和运行仍待验证；未引入实验 GC 补丁。记录：~/Codex/FUD/release-shared-package-2026-12-31/RESULTS.md。 |
| 20 | 待做 | Website 解析 FUD 响应，保留粘贴/WebP/草稿/占位符/错误行为。 |
| 21 | 待做 | 内置 Nginx 上传和下载转发 FUD，不再读取 Patchy 宿主机目录；保留真实 IP、限频、授权和 2176 KiB 请求上限。 |
| 22 | 待做 | Quadlet 替换 Patchy，独立上传卷，无额外宿主端口；PG 5432 暂时保留。 |
| 23 | 待做 | 安装脚本拉取镜像、配置/启动依赖；不自动更新已有 alias。 |
| 24 | 待做 | 完整代理链：授权/CSRF/真实 IP/限频/实际 2 MiB/图片显示/重启持久化；不擅自操作线上。 |
| 25 | 待做 | 删除确认无调用的 Website 旧转发、ImageType 和相关测试；不保留绕过授权的上传入口。 |
| 26 | 待做 | 静态与实际 mount 审计：Patchy config/data/locales、Nginx files bind mount 全部去除。旧 task alias 需用户手动改为 public 命名卷。 |
| 27 | 待做 | 独立运行/shard/ENV/API/备份恢复/升级回退文档，区分已验证与未验证。 |

## 后续增强：不阻塞主线

- [ ] 共享上传 watchdog：单独研究用一个 Isolated 执行上下文监控全部活动上传，到期主动中断读取，覆盖持续慢发 chunk 长度行等外层检查无法及时执行的情况。先验证跨线程取消读取、完成/超时竞态、keep-alive 不误伤下一请求、原异常保留、文件和名额清理及监控线程退出；不为每次上传创建线程，不跨线程直接修改 LimitedBody 的非原子状态。现有 deadline 检查先保留。
- [x] 默认下载策略：位图、音视频允许 inline，HTML/SVG/PDF 等其余类型 attachment；GET/HEAD/Range 一致，不增加配置或查询参数。
- [ ] 原始下载文件名：暂缓，不引入元数据存储或下载文件名参数；当前保留已有扩展名，只有无扩展名且识别失败才补 .bin，不实现文件管理 UI。
- [ ] gzip：GZIP_ENABLED 默认关闭，关闭时不生成或选择副本，不删除旧副本。先做 BMP，SVG 上传策略单独确认；原子生成，仅保留比原文件小的副本。下载核对 gzip;q=0、Vary、Content-Type、HEAD、304、Range，不只判断头中是否出现 gzip。
- [ ] 去重：先测重复率和收益，候选 SHA-256 在服务端流式计算；不为理论速度引入 XXH3/WASM/C 构建依赖。按实际收到字节去重，不含文件名/mtime，不做视觉相似匹配。
- [ ] 摘要查询：若采用去重，提供 GET/HEAD 查询，命中返回公开 URL；不公开临时文件或上传者信息，检查摘要格式并限频。接受已知摘要可被用于探测文件存在的边界。
- [ ] 小型浏览器 JS：uploadImage(file) 封装摘要计算、查询、未命中上传。一次函数调用不是一次 HTTP 请求；自定义上传头可选，不绑定 CSRF 或 DOM，不固定 multipart Content-Type。
- [ ] 两阶段上传命中时不发图片，未命中多一次查询。仅图片 POST 携带摘要不能保证跳过上传；Chromium 慢速实验中早响应仍发完整内容，断连会使 fetch 失败，不再承诺单 PUT 解决。
- [ ] 同剪贴板重复粘贴需实测：同浏览器/跨浏览器 WebP 重新编码可能影响摘要。浏览器 Web Crypto 非流式且需要安全上下文，评估实际开销。
- [ ] 若只省磁盘，离线查重工具可作为替代；不在服务中内置扫描/删除/链接维护。
- [ ] 预览图第一步：独立等比模块，默认宽 800/高 600，不裁剪、不放大，小图/压缩无收益则复用原图。限制像素、处理并发和内存，不只限制压缩文件字节。
- [ ] 预览图第二步：上传结果返回预览/原图 URL，Website 正文用预览、点击新标签打开原图。只保存实际上传版本，不保留浏览器转换前文件。
- [ ] crimage 当前不支持有损 WebP/AVIF，不能假设能处理 Website 实际输入；先解决格式支持再接入，动画不静默丢帧，不预先引入图像依赖。
- [ ] 小文件缓存：先利用浏览器/CDN/OS 页缓存；有基线证据后才增加可关闭的有界内存缓存，保护索引/淘汰并发，不持锁做 IO，不读取文件来回答 HEAD/304。

## 本地参考与最后审查

参考项目位于 Website 下。Patchy：流式上传、失败清理和缓存；transfer_more：简单接口和文件组织；Kemal/标准库：文件发送、multipart、退出边界；Blossom：摘要/原子存储；image-server：分层组织与性能测量。jgaskins/pipe 仅在标准 IO.copy 的实测瓶颈成立时评估，不为名字像流式就添加依赖。

最后再检查：是否整文件载入内存、是否重复复制/解码、HEAD/304 是否无谓读盘、每请求是否扫描目录、锁是否串行化传输、文件句柄/上传名额/临时文件是否泄漏、缓冲/并发是否有界。
记录可复现证据，不凭 ping/pong benchmark 或框架排名推断真实文件服务性能。

已对接收的 TCP 连接启用 TCP_NODELAY，避免小响应等待合并发送，保留 HTTP 用户态缓冲；普通 release 编译版的上传、下载及小文件对照结果记录在 ~/Codex/FUD/benchmark-2026-12-30/RESULTS.md。Alpine 多 worker 的性能差异另行调查，不与此项混为一谈。
