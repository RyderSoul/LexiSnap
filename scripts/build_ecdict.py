#!/usr/bin/env python3
"""
LexiSnap ECDICT SQLite Builder

Supports:
  1. --sample   : Build the curated built-in starter database (Resources/sample_ecdict.sqlite)
  2. --csv PATH : Convert an official ECDICT ecdict.csv into an indexed SQLite stardict database
  3. --download : Download official ECDICT ecdict.csv from skywind3000/ECDICT and build SQLite DB

Examples:
  python3 scripts/build_ecdict.py --sample --output Resources/sample_ecdict.sqlite
  python3 scripts/build_ecdict.py --download --output ~/Library/Application\\ Support/LexiSnap/stardict.db
  python3 scripts/build_ecdict.py --csv ~/Downloads/ecdict.csv --output ~/Library/Application\\ Support/LexiSnap/stardict.db
"""

import argparse
import csv
import os
import shutil
import sqlite3
import sys
import tempfile
import urllib.request
from pathlib import Path

ECDICT_CSV_URLS = [
    "https://raw.githubusercontent.com/skywind3000/ECDICT/master/ecdict.csv",
]

SCHEMA_SQL = """
CREATE TABLE IF NOT EXISTS stardict (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    word VARCHAR(64) NOT NULL UNIQUE COLLATE NOCASE,
    sw VARCHAR(64) NOT NULL,
    phonetic VARCHAR(64),
    definition TEXT,
    translation TEXT,
    pos VARCHAR(16),
    collins INTEGER DEFAULT 0,
    oxford INTEGER DEFAULT 0,
    tag VARCHAR(64),
    bnc INTEGER DEFAULT 0,
    frq INTEGER DEFAULT 0,
    exchange TEXT,
    detail TEXT,
    audio TEXT
);
CREATE INDEX IF NOT EXISTS idx_stardict_sw ON stardict (sw);
"""

# Curated high-frequency + engineering + VOCAB.md starter entries so LexiSnap works out of the box
# Format: (word, phonetic, definition, translation, pos, collins, oxford, tag, bnc, frq, exchange)
SAMPLE_ENTRIES = [
    ("adopt", "əˈdɒpt", "v. choose to take up, follow, or use", "vt. 采纳, 选用, 采用, 收养\\nvi. 过继", "v:100", 4, 1, "gk cet4 cet6 ky toefl ielts", 1420, 1380, "p:adopted/d:adopted/i:adopting/3:adopts"),
    ("adopted", "əˈdɒptɪd", "adj. chosen or legally taken up", "adj. 被采纳的, 被收养的\\nv. 采纳 (adopt 的过去式/过去分词)", "j:55/v:45", 2, 0, "cet4", 4200, 4100, "0:adopt/1:pd"),
    ("adapt", "əˈdæpt", "v. become adjusted to new conditions; make suitable for a new use", "vt. 使适应, 改编, 适配\\nvi. 适应", "v:100", 4, 1, "gk cet4 cet6 ky toefl ielts", 1850, 1790, "p:adapted/d:adapted/i:adapting/3:adapts"),
    ("efficient", "ɪˈfɪʃnt", "adj. achieving maximum productivity with minimum wasted effort or expense", "adj. 高效的, 省电省力的, 有效率的", "j:100", 3, 1, "gk cet4 cet6 ky ielts", 2100, 1950, "r:more efficient/t:most efficient"),
    ("effective", "ɪˈfektɪv", "adj. successful in producing a desired or intended result", "adj. 有效的, 生效的, 实际的", "j:100", 4, 1, "gk cet4 cet6 ky ielts", 820, 790, "r:more effective/t:most effective"),
    ("efficiency", "ɪˈfɪʃnsi", "n. the state or quality of being efficient", "n. 效率, 效能, 功效", "n:100", 3, 1, "gk cet4 cet6 ky ielts", 2400, 2250, "s:efficiencies"),
    ("already", "ɔːlˈredi", "adv. before or by now or the time in question", "adv. 已经, 早已", "r:100", 5, 1, "zk gk cet4", 260, 240, ""),
    ("ready", "ˈredi", "adj. in a suitable state for an activity, action, or situation", "adj. 准备好的, 现成的, 乐意的", "j:100", 5, 1, "zk gk cet4", 510, 480, "r:readier/t:readiest"),
    ("previous", "ˈpriːviəs", "adj. existing or occurring before in time or order", "adj. 之前的, 上一个的, 先前的", "j:100", 4, 1, "gk cet4 cet6 ky", 950, 910, ""),
    ("priority", "praɪˈɒrəti", "n. a thing that is regarded as more important than another", "n. 优先事项, 优先级, 优先权", "n:100", 4, 1, "cet4 cet6 ky toefl ielts", 1890, 1810, "s:priorities"),
    ("performance", "pəˈfɔːməns", "n. the action or process of carrying out or accomplishing an action; capabilities of a machine", "n. 性能, 表现, 执行, 演出", "n:100", 4, 1, "gk cet4 cet6 ky", 780, 740, "s:performances"),
    ("prefer", "prɪˈfɜː(r)", "v. like one thing or person better than another", "vt. 更喜欢, 宁愿, 偏爱", "v:100", 4, 1, "zk gk cet4", 1250, 1180, "p:preferred/d:preferred/i:preferring/3:prefers"),
    ("flexible", "ˈfleksəbl", "adj. capable of bending easily without breaking; able to be easily modified", "adj. 灵活的, 弹性的, 可变通的", "j:100", 3, 1, "gk cet4 cet6 ky ielts", 2680, 2510, ""),
    ("reflect", "rɪˈflekt", "v. throw back heat, light, or sound; think deeply or carefully about", "vt. 反射, 反映, 体现\\nvi. 反思", "v:100", 4, 1, "gk cet4 cet6 ky", 1190, 1120, "p:reflected/d:reflected/i:reflecting/3:reflects"),
    ("significantly", "sɪɡˈnɪfɪkəntli", "adv. in a sufficiently great or important way as to be worthy of attention", "adv. 显著地, 大幅地, 明显地", "r:100", 4, 1, "cet4 cet6 ky toefl ielts", 1620, 1540, "0:significant"),
    ("significant", "sɪɡˈnɪfɪkənt", "adj. sufficiently great or important to be worthy of attention", "adj. 显著的, 重大的, 有意义的", "j:100", 4, 1, "gk cet4 cet6 ky ielts", 910, 880, ""),
    ("compatible", "kəmˈpætəbl", "adj. able to exist or occur together without conflict", "adj. 兼容的, 协调的, 能共存的", "j:100", 2, 1, "cet4 cet6 ky toefl ielts", 3900, 3600, ""),
    ("reliable", "rɪˈlaɪəbl", "adj. consistently good in quality or performance; able to be trusted", "adj. 可靠的, 可信赖的, 稳健的", "j:100", 3, 1, "gk cet4 cet6 ky", 2750, 2600, ""),
    ("estimate", "ˈestɪmeɪt", "v. roughly calculate or judge the value, number, quantity, or extent of", "vt. 估算, 评估, 预计\\nn. 估计, 预算", "v:60/n:40", 4, 1, "cet4 cet6 ky toefl ielts", 1560, 1490, "p:estimated/d:estimated/i:estimating/3:estimates/s:estimates"),
    ("available", "əˈveɪləbl", "adj. able to be used or obtained; at someone's disposal", "adj. 可用的, 可获得的, 有空的", "j:100", 5, 1, "gk cet4 cet6", 420, 400, ""),
    ("alternative", "ɔːlˈtɜːnətɪv", "n. one of two or more available possibilities; adj. available as another possibility", "n. 替代方案, 备选项\\nadj. 替代的, 供选择的", "n:55/j:45", 4, 1, "gk cet4 cet6 ky ielts", 1340, 1290, "s:alternatives"),
    ("affect", "əˈfekt", "v. have an effect on; make a difference to", "vt. 影响, 作用, 感动", "v:100", 4, 1, "gk cet4 cet6 ky", 870, 840, "p:affected/d:affected/i:affecting/3:affects"),
    ("effect", "ɪˈfekt", "n. a change which is a result or consequence of an action or other cause", "n. 效果, 影响, 作用\\nvt. 实现, 引起", "n:95/v:5", 5, 1, "gk cet4 cet6", 390, 370, "s:effects"),
    ("launch", "lɔːntʃ", "v. start or set in motion an activity or enterprise", "vt. 发布, 上线, 启动, 发射\\nn. 发布, 发射", "v:65/n:35", 4, 1, "gk cet4 cet6 ky", 1480, 1410, "p:launched/d:launched/i:launching/3:launches/s:launches"),
    ("delay", "dɪˈleɪ", "v. make someone or something late or slow", "vt. 延误, 推迟, 耽搁\\nn. 延迟, 延误", "v:55/n:45", 4, 1, "gk cet4 cet6", 1920, 1850, "p:delayed/d:delayed/i:delaying/3:delays/s:delays"),
    ("delayed", "dɪˈleɪd", "adj. happening later than planned or expected", "adj. 延误的, 延迟的\\nv. 推迟 (delay 的过去式/过去分词)", "j:60/v:40", 2, 0, "cet4", 4600, 4400, "0:delay/1:pd"),
    ("permission", "pəˈmɪʃn", "n. consent or authorization", "n. 权限, 允许, 许可", "n:100", 3, 1, "gk cet4 cet6", 2050, 1980, "s:permissions"),
    ("schedule", "ˈʃedjuːl", "n. a plan for carrying out a process or procedure; v. arrange or plan to take place at a particular time", "n. 日程, 时间表, 计划\\nvt. 安排, 预定", "n:60/v:40", 4, 1, "gk cet4 cet6 ky", 1690, 1610, "p:scheduled/d:scheduled/i:scheduling/3:schedules/s:schedules"),
    ("timeout", "ˈtaɪmaʊt", "n. a cancellation or cessation that automatically occurs when a predefined interval passes", "n. 超时, 暂停", "n:100", 1, 0, "toefl", 9800, 8200, "s:timeouts"),
    ("access", "ˈækses", "n. the means or opportunity to approach or enter a place; v. approach or enter", "n. 访问, 接入, 入口, 权限\\nvt. 访问, 存取", "n:75/v:25", 4, 1, "gk cet4 cet6 ky", 790, 760, "p:accessed/d:accessed/i:accessing/3:accesses"),
    ("adrenaline", "əˈdrenəlɪn", "n. a hormone secreted by the adrenal glands that increases heart rate and energy", "n. 肾上腺素", "n:100", 2, 0, "ielts", 8400, 7900, ""),
    ("choose", "tʃuːz", "v. pick out or select as being the best or most appropriate", "vt. 选择, 挑选, 决定", "v:100", 5, 1, "zk gk cet4", 460, 440, "p:chose/d:chosen/i:choosing/3:chooses"),
    ("require", "rɪˈkwaɪə(r)", "v. need for a particular purpose", "vt. 需要, 要求, 规定", "v:100", 5, 1, "gk cet4 cet6", 410, 395, "p:required/d:required/i:requiring/3:requires"),
    ("support", "səˈpɔːt", "v. bear all or part of the weight of; give assistance to", "vt. 支持, 支撑, 兼容\\nn. 支持, 帮助", "v:55/n:45", 5, 1, "zk gk cet4", 350, 330, "p:supported/d:supported/i:supporting/3:supports/s:supports"),
    ("issue", "ˈɪʃuː", "n. an important topic or problem for debate or discussion; v. supply or distribute", "n. 问题, 故障, 议题, 期号\\nvt. 发布, 签发", "n:80/v:20", 5, 1, "gk cet4 cet6", 340, 325, "p:issued/d:issued/i:issuing/3:issues/s:issues"),
    ("avoid", "əˈvɔɪd", "v. keep away from or stop oneself from doing something", "vt. 避免, 避开, 防止", "v:100", 4, 1, "zk gk cet4", 710, 690, "p:avoided/d:avoided/i:avoiding/3:avoids"),
    ("feature", "ˈfiːtʃə(r)", "n. a distinctive attribute or aspect of something", "n. 功能, 特性, 特色\\nvt. 以…为特色", "n:75/v:25", 4, 1, "gk cet4 cet6", 830, 800, "p:featured/d:featured/i:featuring/3:features/s:features"),
    ("improve", "ɪmˈpruːv", "v. make or become better", "vt. 改善, 提高, 改进\\nvi. 变好", "v:100", 5, 1, "zk gk cet4", 640, 615, "p:improved/d:improved/i:improving/3:improves"),
    ("version", "ˈvɜːʃn", "n. a particular form of something differing in certain respects from an earlier form", "n. 版本, 译本, 说法", "n:100", 4, 1, "gk cet4 cet6", 920, 890, "s:versions"),
    ("instead", "ɪnˈsted", "adv. as an alternative or substitute", "adv. 反而, 代替, 而不是", "r:100", 5, 1, "zk gk cet4", 490, 470, ""),
    ("instead of", "ɪnˈsted əv", "prep. in place of; rather than", "prep. 而不是, 代替", "p:100", 0, 1, "zk gk", 0, 0, ""),
    ("make sure", "meɪk ʃʊə(r)", "v. establish that something is definitely so; ensure", "v. 确保, 核实, 务必做到", "v:100", 0, 1, "zk gk", 0, 0, ""),
    ("deal with", "diːl wɪð", "v. take measures concerning; handle or solve", "v. 处理, 解决, 应对", "v:100", 0, 1, "zk gk cet4", 0, 0, ""),
    ("due to", "djuː tuː", "prep. caused by or ascribable to", "prep. 由于, 因为", "p:100", 0, 1, "gk cet4", 0, 0, ""),
    ("such as", "sʌtʃ æz", "prep. for example; of the kind that", "prep. 例如, 诸如", "p:100", 0, 1, "zk gk", 0, 0, ""),
    ("battery life", "ˈbætəri laɪf", "n. the time a rechargeable battery can power a device before needing recharge", "n. 电池续航时间", "n:100", 0, 0, "", 0, 0, ""),
    ("battery health", "ˈbætəri helθ", "n. maximum capacity of a battery relative to when it was new", "n. 电池健康度（最大容量老化程度）", "n:100", 0, 0, "", 0, 0, ""),
    ("check out", "tʃek aʊt", "v. settle one's hotel bill before leaving; examine or look at", "v. 退房, 结账, 查看/了解", "v:100", 0, 1, "zk gk", 0, 0, ""),
    ("make a decision", "meɪk ə dɪˈsɪʒn", "v. reach a conclusion after consideration", "v. 做决定", "v:100", 0, 1, "zk gk", 0, 0, ""),
    ("laptop", "ˈlæptɒp", "n. a computer that is portable and suitable for use while travelling", "n. 笔记本电脑", "n:100", 3, 1, "gk cet4", 3100, 2900, "s:laptops"),
    ("capacity", "kəˈpæsəti", "n. the maximum amount that something can contain or produce", "n. 容量, 能力, 产能", "n:100", 4, 1, "gk cet4 cet6 ky", 1450, 1390, "s:capacities"),
    ("remake", "ˈriːmeɪk", "v. make again or differently; n. a film or game that has been filmed or made again", "n. 重制版, 翻拍\\nvt. 重做, 重制", "n:60/v:40", 2, 0, "", 6200, 5800, "p:remade/d:remade/i:remaking/3:remakes/s:remakes"),
    ("sync", "sɪŋk", "v. cause to occur or operate at the same time or rate", "v. 同步\\nn. 同步", "v:60/n:40", 2, 0, "", 5400, 4900, "p:synced/d:synced/i:syncing/3:syncs"),
    ("offline", "ˌɒfˈlaɪn", "adj. not controlled by or directly connected to a computer or the internet", "adj. 离线的, 脱机的\\nadv. 离线地", "j:80/r:20", 2, 1, "cet4", 4900, 4300, ""),
    ("latency", "ˈleɪtənsi", "n. the delay before a transfer of data begins following an instruction", "n. 延迟, 潜伏期", "n:100", 1, 0, "gre", 8900, 7600, "s:latencies"),
    ("throughput", "ˈθruːpʊt", "n. the amount of material or items passing through a system or process", "n. 吞吐量, 处理能力", "n:100", 1, 0, "toefl", 9400, 8100, ""),
    ("resilient", "rɪˈzɪliənt", "adj. able to withstand or recover quickly from difficult conditions", "adj. 有韧性的, 抗压的, 可快速恢复的", "j:100", 2, 0, "ielts toefl gre", 5100, 4800, ""),
    ("scalable", "ˈskeɪləbl", "adj. able to be changed in size or scale", "adj. 可扩展的, 可伸缩的", "j:100", 1, 0, "", 8200, 7200, ""),
    ("deprecated", "ˈdeprəkeɪtɪd", "adj. discouraged from use in favor of a newer alternative", "adj. 已弃用的, 不推荐使用的", "j:100", 1, 0, "gre", 9200, 7800, "0:deprecate/1:pd"),
    ("deprecate", "ˈdeprəkeɪt", "v. express disapproval of; mark software feature as obsolete", "vt. 弃用, 反对, 贬低", "v:100", 1, 0, "gre", 9600, 8500, "p:deprecated/d:deprecated/i:deprecating/3:deprecates"),
    ("concurrent", "kənˈkʌrənt", "adj. existing, happening, or done at the same time", "adj. 并发的, 同时发生的", "j:100", 2, 0, "toefl gre", 6100, 5700, ""),
    ("atomic", "əˈtɒmɪk", "adj. relating to an atom; indivisible as a single operation", "adj. 原子的, 不可分割的（原子操作）", "j:100", 3, 1, "gk cet4 cet6", 3400, 3200, ""),
    ("fallback", "ˈfɔːlbæk", "n. an alternative plan that may be used in an emergency or when the primary method fails", "n. 回退方案, 备用机制, 兜底方案", "n:100", 1, 0, "", 8700, 7400, "s:fallbacks"),
    ("stream", "striːm", "n. a continuous flow of liquid, air, or data; v. transmit or receive data continuously", "n. 流, 流式传输, 小溪\\nvt. 流式传输", "n:70/v:30", 4, 1, "gk cet4 cet6", 1510, 1460, "p:streamed/d:streamed/i:streaming/3:streams/s:streams"),
    ("context", "ˈkɒntekst", "n. the circumstances that form the setting for an event, statement, or idea", "n. 语境, 上下文, 背景", "n:100", 4, 1, "gk cet4 cet6 ky ielts", 890, 860, "s:contexts"),
    ("subtle", "ˈsʌtl", "adj. so delicate or precise as to be difficult to analyze or describe", "adj. 微妙的, 细微的, 巧妙的", "j:100", 3, 1, "cet6 ky toefl ielts gre", 2950, 2810, "r:subtler/t:subtlest"),
    ("intuitive", "ɪnˈtjuːɪtɪv", "adj. easy to understand or operate without explicit instruction", "adj. 直观的, 凭直觉的, 易上手的", "j:100", 2, 0, "cet6 toefl ielts gre", 5300, 4950, ""),
    ("concise", "kənˈsaɪs", "adj. giving a lot of information clearly and in a few words", "adj. 简明的, 简洁的, 精炼的", "j:100", 2, 0, "cet6 ky toefl ielts gre", 6400, 5900, ""),
    ("study", "ˈstʌdi", "v. devote time and attention to acquiring knowledge; n. detailed investigation", "v. 学习, 研究\\nn. 学习, 研究, 书房", "v:50/n:50", 5, 1, "zk gk cet4", 290, 275, "p:studied/d:studied/i:studying/3:studies/s:studies"),
    ("run", "rʌn", "v. move at a speed faster than a walk; operate or execute a program", "v. 运行, 跑, 经营\\nn. 运行, 跑步", "v:75/n:25", 5, 1, "zk gk cet4", 180, 170, "p:ran/d:run/i:running/3:runs/s:runs"),
    ("go", "ɡəʊ", "v. move from one place to another; proceed", "vi. 去, 进行, 运转", "v:100", 5, 1, "zk gk cet4", 65, 60, "p:went/d:gone/i:going/3:goes"),
    ("good", "ɡʊd", "adj. to be desired or approved of", "adj. 好的, 优秀的, 令人满意的", "j:95/n:5", 5, 1, "zk gk cet4", 90, 85, "r:better/t:best"),
    ("child", "tʃaɪld", "n. a young human being below the age of puberty", "n. 孩子, 儿童", "n:100", 5, 1, "zk gk cet4", 150, 145, "s:children"),
    ("want", "wɒnt", "v. have a desire to possess or do something", "vt. 想要, 需要", "v:100", 5, 1, "zk gk cet4", 110, 105, "p:wanted/d:wanted/i:wanting/3:wants"),
    ("need", "niːd", "v. require because it is essential or very important", "v. 需要, 必须\\nn. 需要, 需求", "v:70/n:30", 5, 1, "zk gk cet4", 125, 120, "p:needed/d:needed/i:needing/3:needs/s:needs"),
    ("help", "help", "v. make it easier or possible for someone to do something", "v. 帮助, 有助于\\nn. 帮助", "v:65/n:35", 5, 1, "zk gk cet4", 190, 185, "p:helped/d:helped/i:helping/3:helps"),
    ("coffee", "ˈkɒfi", "n. a hot drink made from the roasted and ground seeds of a tropical shrub", "n. 咖啡", "n:100", 4, 1, "zk gk cet4", 1150, 1100, "s:coffees"),
    ("water", "ˈwɔːtə(r)", "n. a colorless, transparent, odorless liquid", "n. 水\\nvt. 浇水", "n:90/v:10", 5, 1, "zk gk cet4", 215, 210, "p:watered/d:watered/i:watering/3:waters/s:waters"),
    ("change", "tʃeɪndʒ", "v. make or become different; n. an act or process through which something becomes different", "v. 改变, 更换\\nn. 变化, 零钱", "v:55/n:45", 5, 1, "zk gk cet4", 230, 225, "p:changed/d:changed/i:changing/3:changes/s:changes"),
    ("fast", "fɑːst", "adj. moving or capable of moving at high speed", "adj. 快的, 迅速的\\nadv. 快速地", "j:60/r:40", 5, 1, "zk gk cet4", 620, 600, "r:faster/t:fastest"),
    ("problem", "ˈprɒbləm", "n. a matter or situation regarded as unwelcome or harmful and needing to be dealt with", "n. 问题, 难题", "n:100", 5, 1, "zk gk cet4", 240, 235, "s:problems"),
    ("leave", "liːv", "v. go away from; allow to remain", "v. 离开, 留下\\nn. 休假, 许可", "v:85/n:15", 5, 1, "zk gk cet4", 250, 245, "p:left/d:left/i:leaving/3:leaves"),
    ("take", "teɪk", "v. lay hold of with one's hands; require or use up time", "vt. 拿, 花费（时间）, 采取", "v:100", 5, 1, "zk gk cet4", 75, 70, "p:took/d:taken/i:taking/3:takes"),
    ("build", "bɪld", "v. construct by putting parts or material together", "vt. 构建, 建造, 建立", "v:95/n:5", 5, 1, "zk gk cet4", 360, 350, "p:built/d:built/i:building/3:builds"),
    ("deploy", "dɪˈplɔɪ", "v. bring software or resources into effective action", "vt. 部署, 调动, 配置", "v:100", 3, 0, "cet6 toefl ielts", 3300, 3100, "p:deployed/d:deployed/i:deploying/3:deploys"),
    ("cache", "kæʃ", "n. an auxiliary memory from which high-speed retrieval is possible", "n. 缓存, 贮藏物\\nvt. 缓存", "n:75/v:25", 2, 0, "toefl gre", 5900, 5200, "p:cached/d:cached/i:caching/3:caches/s:caches"),
    ("parse", "pɑːs", "v. analyze a string or text into logical syntactic components", "vt. 解析, 语法分析", "v:100", 1, 0, "gre", 8100, 7100, "p:parsed/d:parsed/i:parsing/3:parses"),
    ("trigger", "ˈtrɪɡə(r)", "v. cause an event or situation to happen or exist", "vt. 触发, 引起\\nn. 触发器, 扳机", "v:65/n:35", 3, 1, "cet4 cet6 ky ielts", 2450, 2320, "p:triggered/d:triggered/i:triggering/3:triggers/s:triggers"),
    ("workflow", "ˈwɜːkfləʊ", "n. the sequence of processes through which a piece of work passes", "n. 工作流, 流程", "n:100", 1, 0, "", 7600, 6800, "s:workflows"),
    ("benchmark", "ˈbentʃmɑːk", "n. a standard or point of reference against which things may be compared", "n. 基准测试, 标杆\\nvt. 做基准评测", "n:80/v:20", 2, 0, "ielts toefl", 4500, 4100, "p:benchmarked/d:benchmarked/i:benchmarking/3:benchmarks/s:benchmarks"),
    ("optimize", "ˈɒptɪmaɪz", "v. make the best or most effective use of a situation, opportunity, or resource", "vt. 优化, 使最优化", "v:100", 2, 0, "cet6 toefl ielts", 4800, 4400, "p:optimized/d:optimized/i:optimizing/3:optimizes"),
    ("verify", "ˈverɪfaɪ", "v. make sure or demonstrate that something is true, accurate, or justified", "vt. 验证, 核实, 查证", "v:100", 3, 1, "cet4 cet6 ky toefl ielts", 3150, 2980, "p:verified/d:verified/i:verifying/3:verifies"),
]


def strip_word(word: str) -> str:
    return "".join(ch.lower() for ch in word if ch.isalnum())


def parse_int(val: str) -> int:
    try:
        return int(val.strip()) if val and val.strip() else 0
    except ValueError:
        return 0


def init_db(db_path: Path) -> sqlite3.Connection:
    db_path.parent.mkdir(parents=True, exist_ok=True)
    if db_path.exists():
        db_path.unlink()
    conn = sqlite3.connect(str(db_path))
    conn.execute("PRAGMA synchronous = OFF;")
    conn.execute("PRAGMA journal_mode = MEMORY;")
    conn.executescript(SCHEMA_SQL)
    return conn


def build_sample(output_path: Path) -> None:
    tmp_path = output_path.with_suffix(".sqlite.tmp")
    conn = None
    try:
        conn = init_db(tmp_path)
        seen = set()
        rows = []
        for entry in SAMPLE_ENTRIES:
            word = entry[0]
            if word.lower() in seen:
                continue
            seen.add(word.lower())
            rows.append(
                (
                    word,
                    strip_word(word),
                    entry[1],
                    entry[2],
                    entry[3],
                    entry[4],
                    entry[5],
                    entry[6],
                    entry[7],
                    entry[8],
                    entry[9],
                    entry[10],
                )
            )
        conn.executemany(
            """
            INSERT OR REPLACE INTO stardict
            (word, sw, phonetic, definition, translation, pos, collins, oxford, tag, bnc, frq, exchange)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            """,
            rows,
        )
        conn.commit()
        conn.execute("VACUUM;")
        conn.close()
        conn = None
        shutil.move(str(tmp_path), str(output_path))
        print(f"[LexiSnap] Built sample ECDICT database: {output_path} ({len(rows)} entries)")
    finally:
        if conn is not None:
            conn.close()
        if tmp_path.exists():
            tmp_path.unlink(missing_ok=True)


def build_from_csv(csv_path: Path, output_path: Path) -> None:
    if not csv_path.exists():
        print(f"Error: CSV file not found: {csv_path}", file=sys.stderr)
        sys.exit(1)

    tmp_path = output_path.with_suffix(".db.tmp")
    conn = None
    batch = []
    total = 0

    try:
        csv.field_size_limit(min(sys.maxsize, 10_000_000))
        with csv_path.open("r", encoding="utf-8-sig", errors="replace", newline="") as f:
            reader = csv.DictReader(f)
            if not reader.fieldnames or "word" not in reader.fieldnames:
                raise ValueError(
                    f"Invalid ECDICT CSV header (missing required 'word' column): {reader.fieldnames}"
                )

            conn = init_db(tmp_path)
            for row in reader:
                word = (row.get("word") or "").strip()
                if not word:
                    continue
                batch.append(
                    (
                        word,
                        strip_word(word),
                        row.get("phonetic") or "",
                        row.get("definition") or "",
                        row.get("translation") or "",
                        row.get("pos") or "",
                        parse_int(row.get("collins") or "0"),
                        parse_int(row.get("oxford") or "0"),
                        row.get("tag") or "",
                        parse_int(row.get("bnc") or "0"),
                        parse_int(row.get("frq") or "0"),
                        row.get("exchange") or "",
                    )
                )
                if len(batch) >= 10_000:
                    conn.executemany(
                        """
                        INSERT OR IGNORE INTO stardict
                        (word, sw, phonetic, definition, translation, pos, collins, oxford, tag, bnc, frq, exchange)
                        VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                        """,
                        batch,
                    )
                    total += len(batch)
                    batch.clear()
                    print(f"  Imported {total:,} entries...", end="\r", flush=True)

        if batch and conn is not None:
            conn.executemany(
                """
                INSERT OR IGNORE INTO stardict
                (word, sw, phonetic, definition, translation, pos, collins, oxford, tag, bnc, frq, exchange)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                """,
                batch,
            )
            total += len(batch)

        if total == 0:
            raise ValueError("No valid dictionary entries found in CSV; refusing to overwrite target database.")

        assert conn is not None
        conn.commit()
        print(f"\n[LexiSnap] Optimizing SQLite index ({total:,} entries)...")
        conn.execute("ANALYZE;")
        conn.close()
        conn = None
        shutil.move(str(tmp_path), str(output_path))
        print(f"[LexiSnap] Built full ECDICT SQLite database: {output_path}")
    finally:
        if conn is not None:
            conn.close()
        if tmp_path.exists():
            tmp_path.unlink(missing_ok=True)


def download_and_build(output_path: Path) -> None:
    url = ECDICT_CSV_URLS[0]
    with tempfile.TemporaryDirectory(prefix="lexisnap_ecdict_") as tmpdir:
        csv_path = Path(tmpdir) / "ecdict.csv"
        print(f"[LexiSnap] Downloading official ECDICT CSV from:\n  {url}")
        req = urllib.request.Request(url, headers={"User-Agent": "LexiSnap-ECDICT-Builder/1.0"})
        with urllib.request.urlopen(req, timeout=120) as resp, csv_path.open("wb") as out:
            shutil.copyfileobj(resp, out)
        print(f"[LexiSnap] Download complete ({csv_path.stat().st_size / (1024 * 1024):.1f} MB). Building SQLite...")
        build_from_csv(csv_path, output_path)


def default_output_path() -> Path:
    if sys.platform == "darwin":
        return Path(os.path.expanduser("~/Library/Application Support/LexiSnap/stardict.db"))
    if sys.platform == "win32":
        appdata = os.environ.get("APPDATA") or os.path.expanduser("~")
        return Path(appdata) / "LexiSnap" / "stardict.db"
    xdg = os.environ.get("XDG_DATA_HOME") or os.path.expanduser("~/.local/share")
    return Path(xdg) / "lexisnap" / "stardict.db"


def default_sample_output_path() -> Path:
    return Path(__file__).resolve().parent.parent / "Resources" / "sample_ecdict.sqlite"


def main() -> None:
    parser = argparse.ArgumentParser(description="Build ECDICT SQLite database for LexiSnap")
    group = parser.add_mutually_exclusive_group(required=True)
    group.add_argument("--sample", action="store_true", help="Build curated built-in starter sample DB")
    group.add_argument("--csv", type=Path, help="Convert local ecdict.csv to SQLite DB")
    group.add_argument("--download", action="store_true", help="Download official ecdict.csv and build SQLite DB")
    parser.add_argument(
        "--output",
        type=Path,
        default=None,
        help="Destination SQLite path (defaults to Resources/sample_ecdict.sqlite for --sample, or user data dir stardict.db for --csv/--download)",
    )
    parser.add_argument(
        "--force",
        action="store_true",
        help="Allow --sample to overwrite an existing large (>1 MB) database",
    )
    args = parser.parse_args()
    raw_output = args.output if args.output is not None else (
        default_sample_output_path() if args.sample else default_output_path()
    )
    output_path = Path(os.path.expanduser(str(raw_output)))

    if args.sample:
        if output_path.exists() and output_path.stat().st_size > 1_048_576 and not args.force:
            print(
                f"Error: Refusing to overwrite existing large database ({output_path}) with --sample. "
                "Pass --force or choose a different --output path.",
                file=sys.stderr,
            )
            sys.exit(1)
        build_sample(output_path)
    elif args.csv:
        build_from_csv(Path(os.path.expanduser(str(args.csv))), output_path)
    elif args.download:
        download_and_build(output_path)


if __name__ == "__main__":
    main()
