# Work log

## 2026-12-13 · Cuplivo 6.0 integration

- Based work/cuplivo6 on cuplivo/cuplivo da61772e4 (6.0.0+15). No separate Kelivo patches.
- Preserved the original development directory and captured its source at backup/pre-cuplivo6-20261213 (bc737519c). Git bundle and source ZIP are beside the original checkout.
- Applied the delta from 5ebfef2c6. Kept shared request preparation, Gemini memory blocks, recall and diagnostics. Used the 6.0 chat picker and removed obsolete image routing options. Regenerated localizations. Omitted an iOS example Generated.xcconfig containing local paths.
- Aligned the retrieval fixture with SQLite search initialization, isolated queued test logs and separated direct matches from related hits in the tool test.
- Verified locked dependencies, targeted analysis (rechecked eight integration files after fixes), diff checks and 350 passing Flutter tests including migration, memory, settings and request consistency.
- Windows desktop build, real providers and live data not exercised. Use isolated data for first launch given schema 5 to 8 and sync re-pairing.

## 2026-12-13 — Editable Memory Router
- Reused the memory template editor and sync preferences for separate Chinese and English routing policies. Chat appends the fixed JSON contract at request time.
- Registered both settings and aligned the sync test with the existing Router model policy. Increased test viewport for the injection row.
- 31 focused tests passed. Targeted analysis passed for seven files. Windows executable and live model not retested.

## 2026-12-14 — Android Borzoi preview
- Android chat tools launch a draggable pixel dog via overlay permission and MediaProjection consent. Attach the capture surface only on tap. Preview in memory for five seconds. Hold to stop or use the notification.
- Chat ID passed for later integration. No image persistence, provider request or sound yet.
- 10 sheet tests passed, two Flutter files analyzed cleanly, manifest and resource XML parsed. Android SDK and Java unavailable here. Kotlin compilation, projection lifecycle, gesture behavior and real phone layout remain unverified.

## 2026-12-14 — Borzoi screenshot chat handoff
- Replaced the centered preview with an adjacent, two-second cancel thumbnail. Confirm a vision chat at launch, encode off the UI thread and recheck the session and destination before submitting a new image turn through the view model.
- 15 targeted tests passed, scoped Dart analysis clean. Android ARM64 debug build 16 compiled in isolated packaging copy, same Borzoi package and signing certificate as 15. Source includes three braces-only lint fixes after packaging started.
- Still needs phone validation for background delivery, cancellation and history after restart. Sound and reply bubble deferred.

## 2026-12-14 — Borzoi reactions
- Match the latest screenshot path to its generated assistant ID, including queued turns. Parse the first line only. Display a dismissible short verdict and play a synthesized local bark 0–5 times with optional sound. No extra model request.
- 18 focused tests passed, scoped analysis clean. ARM64 debug APK 17 verified with matching signature and bark asset. Post-build source differences limited to braces and comment placement. Same Flutter SDK diagnostic as 16. Device audio, overlay and provider formatting still need live validation.

## 2026-12-14 — Borzoi 18
- Keep overlay visible during capture, move pixel copying off the main thread, shorten cancel window to 1 s. Test secure-overlay masking on a real phone.
- Local rating rules in launch dialog, fixed output format, separate mute and animation controls, 8 cached pixel poses. Added preview and retained silent/vibrate protection.
- Replaced synthesized sound with a low-pitched mono edit of Broadbeer's public-domain George vuf 1996 (Labrador), https://commons.wikimedia.org/wiki/File:George_vuf_1996.ogg .
- 21 focused tests, targeted analysis, sprite rendering and ARM64 APK 18 signature, audio bytes and editor presence verified. Real device UX and model response pending.

## 2026-12-14 — Borzoi recall and new chat
- Skip automatic recall for capture inputs, including queued copies. Keep fixed context, history and manual sends unchanged.
- Retire the new-chat marker on non-composer sends without consuming typed drafts. Ignore stale entries with model replies on startup while retaining presets.
- Reproduced stale pointer before fix. 14 targeted tests passed including restart and draft retention. Targeted Dart analysis clean. Device latency and UI pending.

## 2026-12-14 — Pixel verdict bubble
- Android overlay only. Cream stepped border, directional tail, five heart meter and numeric rating. Unmodified GNU Unifont 15.0.06 from https://unifoundry.com/pub/unifont/unifont-15.0.06/font-builds/ under SIL OFL 1.1. System fallback if unavailable.
- Kotlin compilation with local motion files passed. JVM preview verified both orientations, bounds and sample Chinese glyphs. Android phone layout pending.

## 2026-12-14 — Borzoi 22
- Android settings share the existing device-local rating override. Recorded, original synthetic (9be41fb59) and custom barks with independent preview. Private file validated before replacement, up to 6 s / 5 MiB. Custom plays once for positive scores.
- Restrict FLAG_SECURE to the pet during frame acquisition. Ordinary system screenshots can include the overlay. Other app restrictions unchanged.
- 39 focused tests plus two preview checks including real test DB after waiting for async writes. Narrow UI reviewed, targeted analysis clean. ARM64 debug 22 signed like 21, audio and 13 assets verified. APK predates formatting-only braces on audio size guard. Device picker, playback and OEM screenshot behavior pending.

## 2026-12-14 — Expandable Borzoi replies
- Carry the matched full reply to the overlay. Tap to read/scroll, tap again to restart the caption timer, long press to dismiss. Keep bark playback independent of toggles.
- Device-local size at launch and caption duration on each reply. Retain default size and 6.2 s.
- 39 focused tests passed, 360px settings preview reviewed, targeted analysis and Kotlin overlay compilation passed. No APK or on-device gesture check. Dot motion changes remain outside this commit.

## 2026-12-14 — Borzoi daily animations
- Integrated Dot's existing motion player and 10 atlases with 11 new daily atlases (70 frames). Random idle every 16–32 s, sleep after 120 s, wake-only tap, double-tap petting and lift/loop/land drag.
- Single capture waits for Android double-tap timeout. Updated launch notice. Local Kotlin overlay compile, timing comparison and simulated gesture transitions passed. No APK or device verification.

## 2026-12-14 — Borzoi action menu
- Hold for evaluation, ask, explanation, translation, sleep or stop. Question captures before keyboard and requires explicit submission. Reuse cancellable preview and existing image pipeline.
- Four device-local prompt overrides. Non-rating turns ignore score-like replies and play a quiet double nod using existing frames.
- 40 targeted tests, Dart analysis, settings layout preview, Android resource linking and overlay Kotlin compile passed. No APK. Check keyboard resizing, outside taps and screenshot timing on device. Android warns about legacy soft-input resize mode.

## 2026-12-19 — Amicivo fork
- Include Android startup art and branding. Three startup widget tests passed. Both READMEs distinguish upstream downloads from this fork.
- Publish a source snapshot based on da61772e4, preserving local development history separately.

## 2026-12-19 — ChatGPT login recovery
- Allow 60 seconds for browser/device login token exchange at both network layers. Keep refresh and polling limits unchanged.
- Clarify browser closure and Chinese failure stages beside the existing device code fallback.
- 100 targeted tests passed. Android account sign-in still needs device verification.

## 2026-12-19 — Memory Router output handling
- Append four JSON examples to the shared format instructions. Normalize fenced JSON, enum case, numeric confidence strings and repeated queries without relaxing permissions or plan consistency.
- Display safe failure categories in the recall card and local logs. No raw model output or additional calls.
- 37 targeted tests passed, scoped analysis clean. Live Luna behavior and Android UI still unverified.

## 2026-12-19 — Borzoi overlay language
- Use the Flutter app language for each Android pet session and bark preview, including menus, notification, capture and permission feedback. Reuse existing Chinese resources without changing system language.
- 11 Flutter tests passed, scoped analysis clean. Kotlin compiled against cached v24 dependencies with one existing keyboard warning. Mixed-language Android device check pending.

## 2026-12-25 — Profile-only snapshot replay
- Reproduced duplicate profile injection after bd26eb41f introduced optional snapshot sections. Recognize profile-only and memory-only prefixes, keeping the earliest identical carrier in request order without editing stored history.
- 75 targeted tests passed, scoped analysis clean. Verified changed profiles, user text boundaries and legacy replay locally. No live provider or device test.

## 2026-12-25 — Repeated profile replay on retries
- Reproduced three identical prefixes in a single frozen payload. Collapse consecutive copies on send only for marked rows, guarding pasted content and templates.
- 76 tests passed including repeated assembly, edited body, segment labels and profile changes. Scoped analysis clean. No live Android retry or provider test.

## 2026-12-25 — Quick memory recall
- Add off/quick/smart modes. Previously configured routers default to quick, previously disabled recall stays off. Smart preserves model and history routing.
- Quick uses one bounded long-term vector query, 2s wait, local keyword fallback only on unavailable vectors/errors. No automatic history lookup. Up to 10 candidates, 5 results and 500 estimated content tokens. Short inputs include part of the prior user turn.
- 73 targeted tests passed, scoped analysis clean. Registry checks include the existing dynamic pet settings. No live provider timing or device build.

## 2026-12-25 — Memory prompt review, phase 1
- Revised six Chinese/English default templates for useful durable facts, confirmed decisions, corrections, batch deduplication and conservative profile updates. No changes to processing, user overrides or storage.
- Added template contract checks. 102 targeted tests passed, scoped analysis clean. Real model extraction quality remains to be measured.

## 2026-12-25 — Background memory organization, phase 2
- Use bounded Unicode-safe head/tail previews in the SQLite worker and in-memory path. Summary text and database schema unchanged.
- Deduplicate normalized candidates by resolved scope and type. Reject invalid automatic classifier decisions, retain explicit tool fallback. Reuse window retry policy when nothing was written, report partial failures without replaying successful writes.
- Distill only global identity facts. Check profile fields under the write lock to preserve manual values and concurrent edits.
- 132 focused tests passed (path_provider warnings in test harness). Fixed the only scoped analyzer lint and reran analysis and all 17 pipeline tests successfully. No live model or APK validation.

## 2026-12-25 — Memory similarity calibration fixtures
- Compare current quick recall, local question extraction and local keyword phrases on 20 fictional queries and 10 memories. Separate direct matches, welcome background associations and unrelated items across thresholds 0.50–0.85. No changes to production scoring, thresholds or query behavior.
- 20 offline tests passed, scoped analysis clean. Live test skipped. To run it explicitly, set AMICIVO_BENCH_LIVE=1 and AMICIVO_BENCH_URL (HTTPS OpenAI-compatible base), AMICIVO_BENCH_MODEL and AMICIVO_BENCH_KEY in the process environment, then run flutter test --no-pub -r expanded test/core/services/memory/memory_similarity_test.dart. Only fictional fixtures sent. Offline scores are synthetic, not a model calibration.

## 2026-12-25 — Quick recall calibration and diagnostics
- Quick only: local question/context extraction or head + tail at 120 code points, device threshold 0.65 in 0.05 steps. No second model, no reindex. Smart and tool cutoffs unchanged.
- Card shows raw visible-vector scores even below cutoff. Saved summaries include max/mean, passed count and threshold. Detailed mode keeps full per-query ID/score lists, no query text or raw exceptions. Added router, retrieval, HTTP stage, elapsed time and stream byte diagnostics.
- Desktop OFOX qwen/text-embedding-v4, 50 fictional queries against 10 memories. Old 0.80 top-5 hit 1/34. Compact 0.65 hit 19/34, 2/9 optional associations, 0 unrelated items. Compact 0.55 hit 24/34, 4/9 associations, 3 unrelated items. Sample measures vector matches before final chat filters.
- 106 offline tests passed (1 opt-in live test skipped there, run separately and passed). Scoped analysis clean. Mobile background plugin unavailable in test harness. No phone build.

## 2026-12-25 — Fixed recent summaries for chat openings
- Per-assistant 0–10 summaries (default 5) under existing past-recall and summary switches. Freeze eligible same-workspace summaries in conversation extras on first eligible send, including empty snapshots. Recheck source access and removal before reuse. Source edits do not rewrite frozen text.
- Reuse existing user-level context handling, include preview and context logging. No extra model calls. Existing summary generation still considers up to 2000 characters of user text per update.
- Scoped analysis clean, 104 focused tests passed including persisted snapshot, UI, scope and profile attachment. No APK or device verification.

## 2026-12-25 — Background dialogue summaries
- Keep raw progress, read up to 60 selected user/assistant text turns, bound new dialogue to ~4000 estimated tokens and notes to 500 code points. Bilingual defaults, preserve custom templates.
- Flush complete short dialogues on chat switch without awaiting generation. Coalesce same-revision requests, discard stale responses and preserve progress on failure. Opening snapshots still freeze independently, so immediate first sends may miss a pending summary.
- 27 targeted tests passed, scoped analysis clean. Flutter test harness lacked path/mobile plugins. Four OFOX Haiku calls on two fictional pairs retained extra task progress but inferred a reaction. Tightened attribution after comparison, no further live calls. No device build.

## 2026-12-25 — Timed opening notes, idle summaries and memory pins
- Freeze source conversation updatedAt with local minute and UTC offset. Keep old date-only openings unchanged.
- Below the normal summary threshold, wait 90 seconds after the latest finished reply. Recheck activity, count and permission before reusing the existing background job. Cancel on switch/disposal. No OS background worker.
- Store optional pins in existing entry payloads without changing fact dates. Pins bypass automatic selection caps within the enabled assistant's visible memories, reuse snapshot ID exclusions and survive archival without being sent while archived. Search keeps ranking within each pin group.
- 129 focused tests passed, 13 files analyzed cleanly. Inspected a 360px Chinese Flutter render with pinned and unpinned entries. No APK build or device validation.

## 2026-12-25 — Per-chat summary editing and exclusion
- Shared sidebar and assistant editor. Save note, cursor and exclusion in one transaction with stale-edit checks, refresh the sorted conversation cache too. Keep existing schema and conversation ordering.
- Exclusion pauses generation and hides notes from frozen/new openings, legacy context and chat_search results. Raw messages remain searchable. Restoring preserves prior frozen text. No summary-first retrieval yet.
- 92 focused tests passed serially after a DLL contention retry, scoped analysis clean after lint fix. Checked 360px Chinese dialog render. No APK or device test.

## 2026-12-25 — Quick recall threshold control
- Replace the 21-item picker with a 0.01 slider, decimal input and reset to 0.65. Persist on release or editing completion using existing settings.
- Mobile and desktop tests passed, inspected Chinese 390px render. Scoped analysis clean. Not included in APK 27.

## 2026-12-25 — Replay dynamic recall at its original user revision
- Dynamic recall previously disappeared on the next send. Store references, excerpt lengths and digests in existing user revision extras, separate from the fixed profile. Replay visible, authorized, matching sources before adding new hits. Deduplicate by source ID and normalized excerpt.
- Do not persist a second message body. Missing or changed sources may drop out, and old unfrozen turns cannot be reconstructed. Temporary chats and groups do not persist these references.
- 111 targeted tests passed (18 retrieval, 93 context and prompts), including three provider preparation paths, retry, preview, cropping and permission changes. Scoped analysis clean. No APK, live cache or device verification.

## 2026-12-25 — Memory digest 1: incremental source reader
- Read selected user and assistant text independently of per-chat summaries. Page 60 messages / ~12k tokens at a time, resume partial Unicode messages. Check revision clocks and permissions before reuse. Edits may restart a thread.
- Reuse MemoryRetriever for scoped lookup, then read adjacent turns by hit ID. Exclude temporary, group, opted-out and other assistant/workspace threads.
- 7 reader + 18 retriever tests passed, scoped analysis clean. No model calls or APK. Reader returns a proposed cursor; publish it only with a successful digest. Model loop, persistence, scheduling and opening injection remain separate steps.

## 2026-12-25 — Memory digest 2: read-only investigation
- DigestAgent.investigateChat uses the explicit summary model and a bounded JSON action loop (5 rounds, 12 reads, 3 minute model/session budget). Text-only transport keeps native and chat tools off. Scope is current chat plus up to 11 eligible recent chats. Search and inspect context or visible memories, recheck revisions and permissions, resolve evidence refs locally.
- Returns provisional findings and the proposed cursor, never publishes, writes memories or schedules work. Reference validation checks provenance, not factual accuracy. Future synthesis must verify and persist findings with their cursor.
- 36 focused tests passed including a two-request loopback provider and simulated multi-thread investigation. Scoped analysis clean. No external requests, device test or APK.

## 2026-12-25 — Memory digest 3: draft, review and publish
- DigestSynthesis.updateChat runs research, bilingual drafting and a fresh review over quoted evidence. Review can correct omissions or veto. Validate citations, explicit removals, unchanged old-only items and 1000-character limit.
- Store one local snapshot per assistant/workspace in chat_storage_meta_rows with source checks and per-chat cursors. Recheck permissions and compare prior state in the publish transaction. Do not persist the research packet. No automatic scheduling or opening injection yet.
- 25 targeted tests passed; scoped analysis clean. Simulated generation and loopback transport only. No real model quality measurement, APK or device test.

## 2026-12-26 — Memory digest 4: idle scheduling
- Queue successful replies locally by user turn group and assistant/workspace/summary-model scope. Require summary + past-chat permissions and an explicit enabled summary model. After 2 quiet hours check for 8 distinct turns, 2 summary advances or a linked high-importance memory since the reply started.
- Persist one-shot wake and limits; resume at startup and foreground, no OS worker. Global 6-hour cooldown and 3 reserved sessions per rolling day, up to 6 batches per session. Retry once then wait for activity. Guard model calls and publication against resumed chats.
- Final 28 targeted tests passed including SQLite signals, simulated time, restart, scope changes and existing summary regressions. Scoped analysis clean. No device, real subscription, APK or opening injection test.

## 2026-12-26 — Memory digest 5: frozen opening
- Freeze a scoped digest beside recent summaries; recheck visibility and escape quoted text. Empty openings stay empty. Preview does not write. Resolve unknown counts before deciding whether the chat is new.
- 61 pipeline and message preparation tests passed. Fixed final brace lint for recheck in phase 6. No device or live provider test.

## 2026-12-26 — 重点记忆摘要设置与整理日志
- 设置 → 记忆 → 重点记忆摘要。按助手和工作区保存整理开关、开场注入、闲置时长和生成长度，共用全局摘要模型。可手动处理选定聊天一批材料、编辑、恢复上一版、清空。
- 清空时保留已读位置并让旧开场副本失效。日志仅留最近 50 条操作、耗时、计数及错误类别，可单独清理。
- 8 个定向测试文件共 103 项通过，定向分析无问题。390×844 中文预览检查及编辑恢复通过，未打包或真机验证。

## 2026-12-26 — 重点记忆摘要 Haiku 实测
- OFOX anthropic/claude-haiku-5.5，隔离内存库与虚构材料。首轮六组五组完成，另复测工程和变更两组一组完成。25 次真实模型调用，估算输入 18000、输出 2506 tokens。
- 跨会话查回灯光参数，混合任务和闲聊过滤有效。出现一次无依据的读研推断。工程首次非 JSON，复测起草遗漏 drop，均未发布。变更两次都保留新数值，仅一次主动补查旧决定。尚未实测已成功保存的旧数值替换。未改生产代码。

## 2026-12-26 — 重点摘要格式容错和证据核对
- 三阶段接受单层 JSON 代码框。仅缺 drop 时按空列表解析，保留旧条目核销、来源和长度校验。调查出现无法解析的文本可用剩余轮次重试一次，不重放工具，仍最多 5 轮。
- 调整历史查证与双语起草、复核要求，过滤临时闲聊，避免标题脑补和无新证据合并旧条目。
- 43 项定向测试通过，定向分析通过。OFOX Haiku 虚构对话四批共 48 次调用。连续六组复测均发布，工程旧开场 40 本、新开场 12 本，白塔漏查。调整提示词后白塔单测一次异常，加入有限重试后复测成功找回松石、3700K、43 分钟。实际重试分支用模拟回复验证，未跑设备或 APK。

## 2026-12-26 — 单对话摘要频率
- 移除停聊 90 秒的强制整理和离开会话、后台回复绕过门槛的路径。自动生成统一检查自上次成功以来的消息增量。
- 单对话 9 项测试通过，包含 30 条门槛、停聊、切换、并发和成功后计数。未调整重点摘要的后台调度。

## 2026-12-26 — 开场摘要冻结边界
- 新版记忆模式下，近期聊天摘要和重点摘要共享首次请求的冻结条件。已有完整回复的旧聊天无快照时不补写；首轮生成中的空回复占位仍允许冻结。保留权限检查。
- 62 项记忆管线和上下文测试通过，覆盖两类摘要同时更新后的新旧会话、预览与空快照。
## 2026-12-26 — 重点摘要手动分批整理
- 新增所选聊天阅读进度、继续一批、整理至最新、从第一条重新整理和本批结束后停止。自动队列独立显示，重读保留共享摘要作为基础，第一批成功发布前不重置进度。
- 定向回归及手机宽度渲染预览 47 项通过，另复测连续整理和重读仅首批重置。未调用真实模型或打包。

## 2026-12-26 — Claude 缓存窗口后刷新开场摘要
- 新版记忆中的普通新消息按已启用的 Claude 缓存配置（含支持该标记的 OpenRouter 路径）判断 5 分钟或 1 小时。从上轮结束到新轮创建保守估算，时间未知时沿用旧快照。
- 窗口到期后仅在快照变化时替换原位置的重点摘要和近期摘要。忽略仅日期、顺序变化。预览、重生成、继续、工具续跑和定时消息不触发刷新。
- 64 项定向测试通过，5 个文件静态分析无问题。未做付费 API 缓存计费验证或 APK 构建。

## 2026-12-26 — 重点摘要模板编辑
- 设置 → 记忆新增查阅原文、起草、复核和共同规则，按提示词语言保存覆盖值。手动与自动整理共享，工具和结构化输出格式由程序追加，保留原有整理触发条件。
- 50 项定向测试通过（同步清单排序修正后复测），9 个文件静态分析通过。手机宽度预览检查了列表与编辑页，图标字体未加载。未调用真实模型或打包。

## 2026-12-26 — 普通会话摘要增量更新
- 记忆模板页与默认模型共用会话摘要设置。默认中英文模板区分保留、追加、整篇修订。无新增只推进阅读位置，不计为重点摘要的新材料。原自定义纯文本模板保留完整替换行为，缺失输入占位符会补齐。
- 21 项摘要与编辑器测试通过，6 文件静态分析无问题。另检查手机宽度预览（测试字体未显示导航图标）。模拟模型验证存储逻辑，未验证真实模型取舍，未打包。
