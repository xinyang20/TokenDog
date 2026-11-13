# R5 账本与定价复核

2026-11-13 在权限 0700 的隔离目录复制计量账本和 WAL，副本通过 SQLite 完整性检查。取样时有 215,171 条已归并记录，覆盖七种来源。下列记录数、金额和体积均由隔离副本计算。

## 结构和数据迁移

版本 12 共用同一份单价条款，条款包含来源、日期、输入、输出及缓存各价和默认缓存档。每条计量记录保留原币金额及其十进制精确值。原因、渠道、价目层级使用英文代码，升级时按旧值映射，不能识别的文字按原始计量重新定价。原来覆盖全部来源的原始事件时间索引只在 Cursor 的待确认记录查询使用，现仅索引 Cursor。其余主要索引服务于实际的按时间、会话和小时查询。旧库空闲页数为 0。

usage.sqlite 由 443,453,440 字节缩至 340,045,824 字节，减少 103,407,616 字节（23.32%）。计价条款 52 条。迁移期间主动终止隔离进程，重新检查版本仍为 11、quick_check=ok。再次打开，最终版 6.577 秒完成升级与 VACUUM。投影与原始事件以 (source,id) 逐条对照，所有 215,171 条保留原有 token。原始 events 双向 EXCEPT 差异均为 0，所有原先已计价记录的金额和精确十进制表示无变化。215,171 条渠道与旧标签的映射全部一致。原因代码有 33 条变化，其中 32 条补齐金额、1 条转为更准确的缺口原因。价目层级有 32 条由无价目变为官方。

按下面的查询，列出升级前后空间占用各自排名前十的表和索引的并集，单位为字节。

~~~sql
SELECT name, SUM(pgsize) AS bytes FROM dbstat GROUP BY name ORDER BY bytes DESC LIMIT 10;
~~~

| 表或索引 | 升级前 | 升级后 |
|---|---|---|
| event_facts | 132427776 | 96821248 |
| events | 67633152 | 58761216 |
| facts_by_session_time | 41230336 | 36306944 |
| facts_by_session_hour | 39772160 | 35041280 |
| facts_by_time | 37466112 | 27406336 |
| raw_by_session | 36384768 | 33796096 |
| events_by_time | 31330304 | 2441216 |
| facts_by_hour | 30109696 | 26599424 |
| codex_quota_windows | 5451776 | 4890624 |
| hourly | 4521984 | 3788800 |
| hourly_time | 3387392 | 2633728 |

额度历史库为 8,925,184 字节、8,579 个读数、648 个历史序列，首次至末次读数约 8.53 天。按当前样本平均每条约 1,040 字节估算，若连续监测 12 个窗口且每个窗口每 5 分钟写一次，约 3.59 MB/天、1.31 GB/年。可见窗口数、历史导入和应用开启时间都会影响实际增长。样本含导入的旧读数，短区间内的连续点可用于修正重置预告和最近一小时的斜率，当前保留原始观测。预测曲线按需读取当前窗口并抽样。

## 定价缺口

以下 SQL 按来源、实际模型键、计费渠道和原因统计。所有 Cursor 行都属于 Cursor 渠道，Devin CLI 行都属于 Devin 渠道。表中展示升级前的完整分组。

~~~sql
SELECT source,model_key,channel,price_reason,COUNT(*),SUM(total)
FROM event_facts WHERE amount IS NULL AND source IN ('cursor','devinCLI','devinDesktop')
GROUP BY source,model_key,channel,price_reason ORDER BY source,SUM(total) DESC;
~~~

| 来源 | 模型键 | 旧原因 | 记录 | 已知 token |
|---|---|---|---|---|
| cursor | grok-bot-default | 路由记录缺少实际模型或适用单价 | 9802 | 846670576 |
| cursor | grok-4.7-high-fast | 汇总记录缺少单次上下文档位 | 58 | 207502000 |
| cursor | grok-bot-automation | 路由记录缺少实际模型或适用单价 | 4216 | 135324080 |
| cursor | grok-4.7-high | 汇总记录缺少单次上下文档位 | 4 | 18550494 |
| cursor | grok-bot-cua | 路由记录缺少实际模型或适用单价 | 510 | 17764379 |
| cursor | cursor auto | 路由记录缺少实际模型或适用单价 | 9 | 2618416 |
| cursor | gemini-2.5-flash | 缺缓存读取计数 | 3 | 653958 |
| cursor | claude-fable-5-thinking-high | 缺缓存读取计数 | 1 | 253269 |
| cursor | claude-opus-5-low | 缺缓存读取计数 | 2 | 16970 |
| cursor | claude-opus-4-7-max | 缺缓存读取计数 | 1 | 16375 |
| cursor | agent_review | 缺该模型与渠道的适用价目 | 1 | — |
| cursor | composer-2-fast | 缺有效输入或输出计数 | 1 | — |
| cursor | cursor-grok-4.5-high | 缺有效输入或输出计数 | 8 | — |
| cursor | cursor-grok-4.6-high-fast | 缺有效输入或输出计数 | 2 | — |
| cursor | gemini-2.5-flash | 缺有效输入或输出计数 | 2 | — |
| devinCLI | claude-opus-5-5-medium | 缺适用的缓存写入单价或时长 | 739 | 142235283 |
| devinCLI | claude-opus-5-5-xhigh | 缺适用的缓存写入单价或时长 | 251 | 94332677 |
| devinCLI | claude-opus-5-5-high | 缺适用的缓存写入单价或时长 | 300 | 49783070 |
| devinCLI | swe-2-high | 未核实该模型的每 token 公开单价 | 111 | 10864037 |
| devinCLI | claude-sonnet-5-5-medium | 缺适用的缓存写入单价或时长 | 77 | 9535454 |
| devinCLI | swe-1-6-slow | 未核实该模型的每 token 公开单价 | 154 | 8026164 |
| devinCLI | claude-opus-5-5-xhigh | 缺缓存写入计数 | 17 | 4080403 |
| devinCLI | claude-opus-5-5-high | 缺缓存写入计数 | 11 | 1664482 |
| devinCLI | claude-opus-5-5-medium | 缺缓存写入计数 | 9 | 1588149 |
| devinCLI | compactor | 路由记录缺少实际模型或适用单价 | 5 | 634434 |
| devinCLI | swe-2-max | 未核实该模型的每 token 公开单价 | 11 | 267690 |
| devinCLI | claude-sonnet-5-5-high | 缺适用的缓存写入单价或时长 | 4 | 105055 |
| devinCLI | gpt-6-astra-medium | 缺缓存读取计数 | 2 | 81958 |
| devinCLI | claude-opus-5-5-xhigh | 缺缓存读取计数 | 1 | 80907 |
| devinCLI | summarizer | 路由记录缺少实际模型或适用单价 | 2 | 57761 |
| devinCLI | gpt-6-sol-medium | 缺缓存读取计数 | 1 | 41087 |
| devinCLI | gpt-6-astra-medium | 缺适用的缓存写入单价或时长 | 1 | 40882 |

Cursor 本机已选导出中，逐条模型字段只有 model。tokenUsage 提供输入、输出、缓存读写和费用，没有服务端实际模型、分调用上下文档或独立总 token。路由名、订阅池和费用都不能还原一次调用的实际模型。缺缓存或上下文档的记录继续保留其原因。参考 [Cursor 官方模型与订阅页](https://cursor.com/docs/models-and-pricing)。

Devin 来源已有 metadata.generation_model。在助手消息的 metadata.metrics 中，输入、缓存读、缓存写和 context_input_tokens 四项同时具备整数值的 4,677 条全部满足「上下文输入 = 输入 + 缓存读 + 缓存写」。对于已知各项已耗尽上下文总数的记录，现在允许用这个独立计数证明所缺缓存项等于零。原实验中漏估的 32 条因此能按内置价目估值，共 6,783,684 token，USD 1.3686956。另 1 条从「缺缓存读取计数」变为「缺适用的缓存写入单价或时长」。其余 1,663 条未估值的记录保留原有原因，共 1,664 条未估值。计量字段只有 cache_creation_tokens，没有写入时长。SWE 原生模型未找到适用于这些事件的公开 API 单价。参考 [Devin 官方计费说明](https://docs.devin.ai/admin/billing)。

下表按来源给出已知 token 和估值覆盖率。本机副本没有用户自定义价目或拉取的公开价目，两个后备层在全部来源均贡献 0 token。

| 来源 | 已知 token | 修复后官方可计价 token | 修复前官方覆盖率 | 修复后官方覆盖率 | 自定义／公开新增 token |
|---|---|---|---|---|---|
| codex | 26185736150 | 24503968821 | 93.5775% | 93.5775% | 0／0 |
| cursor | 1450111108 | 220740591 | 15.2223% | 15.2223% | 0／0 |
| devinCLI | 323419493 | 6783684 | 0% | 2.0975% | 0／0 |
| droid | 14167239 | 14061790 | 99.2557% | 99.2557% | 0／0 |
| dsh | 374971259 | 374708722 | 99.9300% | 99.9300% | 0／0 |
| openCode | 38629785 | 38629785 | 100.0000% | 100.0000% | 0／0 |
| zcode | 3473278 | 3473278 | 100.0000% | 100.0000% | 0／0 |

## 增量重算与一致性

设置中的「全部重算」保留全量重建。内置价目变更、手动模型价、公开价目更新和自动拉取按账本中已应用的价目快照与新快照比较，按模型、渠道、生效区间选择事件。最早价目允许向前沿用，故改变最早价也会影响此前日期。来源累计区间跨价目边界时重新检查。受影响的计量记录及其小时汇总在同一个写事务提交。读连接使用独立快照。汇率在查询时按月份换算，无需修改计量事实。

在两份相同的 215,171 条副本上为 swe-2-high 写入同一组合成价目，只影响 111 条。两次增量重算分别用时 0.0057 秒和 0.0063 秒，另一份执行相同改价后再全量重建，以 SQLite 双向 EXCEPT 逐列比对。计量投影 event_facts（215,171 行）及小时投影 hourly（14,966 行）四个方向的差异计数均为 0。模拟价目只写入演示进程的临时价目文件。

两个定价测试组共 14 项通过。合成测试覆盖 Devin 上下文计量判零、内置价目新增和撤销后的 Factory 自定义模型、生效区间、按渠道筛选、增量与逐条估值相同、读事务一致性、迁移失败后重跑及重复打开。窗口、模型与会话页面的性能由[R5 整体验收](revision-r5-verification.md)统一记录。
