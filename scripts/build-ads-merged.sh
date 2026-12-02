#!/usr/bin/env bash
#
# 生成 dist/ads-merged.mrs
#
# 把多个广告/追踪域名集合求并集，转成 mihomo 的 mrs 二进制格式，供
# openwrt/yunshu.yaml 里的 rule-provider `ads-merged` 使用。
#
# 为什么要有这个脚本：
#   上游里有 yaml/hosts 纯文本源，mihomo 直接加载时瞬时内存占用是 mrs 的
#   数十倍；且各集合互相大量重叠。合并成一个 mrs 后内存与解析开销都最小。
#
# 收录标准（改动前先按这三条核）：
#   1. 最近 6 个月有更新；2. 与并集重叠低于 95%；3. 不能命中国内 CDN/登录/IP
#   关键域名（alicdn、gtimg、qpic、myqcloud、weixin、alipay 等）。
#   已否决：AdAway（2026-04 后停更）、StevenBlack（在其余并集之上增量为 0）、
#   1Hosts（2026-09 后未更新，且大量 DGA 垃圾域名）。
#
# 用法：
#   MIHOMO=/path/to/mihomo ./scripts/build-ads-merged.sh
#   OUT=/tmp/x.mrs MIHOMO=... ./scripts/build-ads-merged.sh
#
# 依赖：curl、python3、mihomo（需支持 convert-ruleset 子命令）
# 输出：dist/ads-merged.mrs、dist/ads-merged.txt、dist/ads-merged.lsr、
#       dist/ads-merged.list 和 dist/build.json
#
# ads-merged.txt 是同一份并集集合的裸域名版本（每行一个域名），供 mosdns
# 的 adblock_set 直接加载。ads-merged.lsr / ads-merged.list 是同一集合的
# Loon 规则集版本（每行 DOMAIN-SUFFIX,<域名>，行内不带策略），两者内容
# 逐字节一致，只是扩展名不同（.lsr 为 Loon 常见命名，.list 为其官方示例命名）。
# 所有产物共用同一集合，杜绝漂移。
#
# 深度去重（每次构建自动执行）：
#   1. 归一化：小写、去行尾空白与结尾点、非 ASCII 转 punycode、去重；
#   2. 后缀覆盖：若集合内存在父级后缀（如 example.com），其所有子域
#      （a.example.com）都是冗余，直接删除，父级保留；不依赖公共后缀表；
#   3. 构建时校验：保留项之间不能互相覆盖、原集合每条都能被保留项命中，
#      并随机抽样删除/保留条目复验，任一失败即构建失败。
#
# 失败即退出，不会产出残缺文件：任何上游下载失败、格式变化、条目数
# 低于健康下限，脚本都以非 0 退出，CI 因此不会发布新版本。
#
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
OUT="${OUT:-$ROOT/dist/ads-merged.mrs}"
TXT_OUT="${TXT_OUT:-$(dirname "$OUT")/ads-merged.txt}"
LSR_OUT="${LSR_OUT:-$(dirname "$OUT")/ads-merged.lsr}"
LIST_OUT="${LIST_OUT:-$(dirname "$OUT")/ads-merged.list}"
META="${META:-$ROOT/dist/build.json}"
MIHOMO="${MIHOMO:-mihomo}"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

command -v "$MIHOMO" >/dev/null 2>&1 || { echo "找不到 mihomo，请设置 MIHOMO=/path/to/mihomo" >&2; exit 1; }
command -v python3 >/dev/null 2>&1 || { echo "需要 python3" >&2; exit 1; }
command -v curl >/dev/null 2>&1 || { echo "需要 curl" >&2; exit 1; }

# name|kind|url|fallback_url
# kind: mrs = 上游已是 mihomo mrs；yaml = 上游是 clash yaml payload
# 主源用 raw.githubusercontent（CI 里最稳），备用 jsdelivr CDN
SRC=(
  "heidai|mrs|https://raw.githubusercontent.com/217heidai/adblockfilters/main/rules/adblockmihomo.mrs|https://cdn.jsdelivr.net/gh/217heidai/adblockfilters@main/rules/adblockmihomo.mrs"
  "anti-ad|mrs|https://raw.githubusercontent.com/privacy-protection-tools/anti-ad.github.io/master/docs/mihomo.mrs|https://cdn.jsdelivr.net/gh/privacy-protection-tools/anti-ad.github.io@master/docs/mihomo.mrs"
  "cats-team|mrs|https://raw.githubusercontent.com/Cats-Team/AdRules/main/adrules-mihomo.mrs|https://cdn.jsdelivr.net/gh/Cats-Team/AdRules@main/adrules-mihomo.mrs"
  "loyalsoldier|yaml|https://raw.githubusercontent.com/Loyalsoldier/clash-rules/release/reject.txt|https://cdn.jsdelivr.net/gh/Loyalsoldier/clash-rules@release/reject.txt"
  "neodevhost|yaml|https://raw.githubusercontent.com/neodevpro/neodevhost/master/clash|https://cdn.jsdelivr.net/gh/neodevpro/neodevhost@master/clash"
  "hagezi|text|https://raw.githubusercontent.com/hagezi/dns-blocklists/main/wildcard/pro.txt|https://cdn.jsdelivr.net/gh/hagezi/dns-blocklists@main/wildcard/pro.txt"
  "oisd|text|https://raw.githubusercontent.com/sjhgvr/oisd/main/domainswild_big.txt|https://cdn.jsdelivr.net/gh/sjhgvr/oisd@main/domainswild_big.txt"
  "bm7|text|https://raw.githubusercontent.com/blackmatrix7/ios_rule_script/master/rule/Clash/Advertising/Advertising_Domain.yaml|https://cdn.jsdelivr.net/gh/blackmatrix7/ios_rule_script@master/rule/Clash/Advertising/Advertising_Domain.yaml"
)

fetch() {
  # $1 主地址  $2 备用地址（可为空）  $3 落地文件
  curl -fsSL --retry 3 --retry-all-errors --retry-delay 5 -m 240 -o "$3" "$1" && return 0
  [ -n "$2" ] || return 1
  echo "  主源失败，改用备用源" >&2
  curl -fsSL --retry 3 --retry-all-errors --retry-delay 5 -m 240 -o "$3" "$2"
}

for s in "${SRC[@]}"; do
  name="${s%%|*}"; rest="${s#*|}"
  kind="${rest%%|*}"; rest="${rest#*|}"
  url="${rest%%|*}"; alt="${rest#*|}"
  printf '下载 %-14s ... ' "$name"
  fetch "$url" "$alt" "$WORK/$name.raw"
  printf 'ok (%s bytes)\n' "$(wc -c < "$WORK/$name.raw" | tr -d ' ')"

  if [ "$kind" = "mrs" ]; then
    # mrs 源：解成每行一个 '+.domain' 的文本；格式不对会在这里转失败
    if ! "$MIHOMO" convert-ruleset domain mrs "$WORK/$name.raw" "$WORK/$name.list" 2>"$WORK/$name.err"; then
      echo "解析失败：$name（mrs）。上游可能改了格式：" >&2
      head -3 "$WORK/$name.err" >&2
      exit 1
    fi
  else
    # yaml / hosts / 纯域名等文本源，直接交给 python 归一化
    cp "$WORK/$name.raw" "$WORK/$name.list"
  fi
done

python3 - "$WORK" "$WORK/merged.yaml" "$WORK/ads-merged.txt" "$WORK/dedup.json" <<'PY'
import json
import os
import random
import re
import sys

work, yaml_path, txt_path, dedup_path = sys.argv[1:5]

# 健康下限：低于它就说明上游改格式或返回了空壳，直接失败
FLOOR = {
    "heidai": 150000,
    "anti-ad": 60000,
    "cats-team": 130000,
    "loyalsoldier": 120000,
    "neodevhost": 120000,
    "hagezi": 150000,
    "oisd": 150000,
    "bm7": 200000,
}
TOTAL_MIN, TOTAL_MAX = 450000, 900000
# 深度去重后的健康下限，防止后缀裁剪逻辑出错把集合删空
DEDUP_MIN = 400000
SAMPLE_SIZE = 200
SAMPLE_SEED = 20261202

IPLIKE = re.compile(r"^[\d.]+$")


def norm(line):
    t = line.strip()
    if not t or t.startswith("#") or t.startswith("payload"):
        return None
    if t.startswith("||"):
        t = t[2:]
        if "^" in t:
            t = t.split("^")[0]
    if t.startswith("- "):
        t = t[2:].strip()
    elif t == "-":
        return None
    if len(t) >= 2 and t[0] == t[-1] and t[0] in "'\"":
        t = t[1:-1].strip()
    while True:
        if t.startswith("+.") or t.startswith("*."):
            t = t[2:]
        elif t.startswith("."):
            t = t[1:]
        else:
            break
    t = t.strip().strip("'\"").lower().rstrip(".")
    if not t or " " in t or "/" in t or "." not in t:
        return None
    # 过滤 IP 和内嵌主机头，这些不是域名
    if IPLIKE.match(t):
        return None
    # 非 ASCII 统一转 punycode，避免 Unicode 与 xn-- 两种写法被当成不同条目
    if not t.isascii():
        try:
            t = t.encode("idna").decode("ascii")
        except UnicodeError:
            return None
    return t.rstrip(".")


def parent_suffixes(domain):
    parts = domain.split(".")
    return [".".join(parts[i:]) for i in range(1, len(parts))]


def rule_bytes(items):
    return sum(len("DOMAIN-SUFFIX,") + len(d) + 1 for d in items)


all_entries = []
domains = set()
for name, floor in FLOOR.items():
    path = os.path.join(work, name + ".list")
    local = set()
    with open(path, "r", errors="replace") as f:
        for line in f:
            d = norm(line)
            if d:
                local.add(d)
                all_entries.append(d)
    sys.stderr.write("  %-14s 条目 %d（下限 %d）\n" % (name, len(local), floor))
    if len(local) < floor:
        sys.stderr.write("异常：%s 只有 %d 条，低于下限 %d，拒绝产出\n" % (name, len(local), floor))
        sys.exit(1)
    domains |= local

before_entries = len(domains)
raw_entries = len(all_entries)
sys.stderr.write("并集去重后 %d 条（原始归一化行 %d）\n" % (before_entries, raw_entries))
if not (TOTAL_MIN <= before_entries <= TOTAL_MAX):
    sys.stderr.write("并集 %d 条超出合理区间 [%d, %d]，拒绝产出\n"
                     % (before_entries, TOTAL_MIN, TOTAL_MAX))
    sys.exit(1)

# 深度去重：整份集合都是 DOMAIN-SUFFIX 语义，父级已在集合里时子域完全冗余。
# 父级必须真实存在于集合中，不按公共后缀表（com.cn / co.uk 等）做任何推断。
kept = set()
for d in sorted(domains):
    if not any(p in domains for p in parent_suffixes(d)):
        kept.add(d)

if not (DEDUP_MIN <= len(kept) <= before_entries):
    sys.stderr.write("异常：后缀裁剪后 %d 条，超出合理区间 [%d, %d]，拒绝产出\n"
                     % (len(kept), DEDUP_MIN, before_entries))
    sys.exit(1)

# 校验 1：保留项不能再被另一个保留项覆盖（保证没有残留冗余）
redundant_kept = [k for k in kept if any(p in kept for p in parent_suffixes(k))]
if redundant_kept:
    sys.stderr.write("校验失败：仍有 %d 条保留项被其他保留项覆盖，例如 %s\n"
                     % (len(redundant_kept), redundant_kept[:3]))
    sys.exit(1)

# 校验 2：原集合每一条都必须能被某个保留项按 DOMAIN-SUFFIX 命中。
# kept ⊆ domains，且每个 domain 都被 kept 的后缀覆盖，即证明去重前后拦截范围等价。
missing = 0
for d in domains:
    if not any(s in kept for s in [d] + parent_suffixes(d)):
        missing += 1
if missing:
    sys.stderr.write("校验失败：%d 条原条目无法被保留集合命中\n" % missing)
    sys.exit(1)

# 校验 3：随机抽样被删条目，确认仍能被某个保留的父后缀命中
removed = sorted(domains - kept)
rng = random.Random(SAMPLE_SEED)
sample_removed = rng.sample(removed, min(SAMPLE_SIZE, len(removed)))
sample_removed_examples = []
for d in sample_removed:
    hits = [p for p in parent_suffixes(d) if p in kept]
    if not hits:
        sys.stderr.write("校验失败：被删条目 %s 找不到命中的保留后缀\n" % d)
        sys.exit(1)
    if len(sample_removed_examples) < 5:
        sample_removed_examples.append({"removed": d, "matched_suffix": hits[0]})

# 校验 4：随机抽样保留条目，确认它们仍是集合内的根，行为与去重前一致
sample_kept = rng.sample(sorted(kept), min(SAMPLE_SIZE, len(kept)))
for k in sample_kept:
    if k not in domains or any(p in kept for p in parent_suffixes(k)):
        sys.stderr.write("校验失败：保留条目 %s 行为不一致\n" % k)
        sys.exit(1)

exact_duplicates = raw_entries - before_entries
subdomain_covered = before_entries - len(kept)
removed_entries = raw_entries - len(kept)
if removed_entries != exact_duplicates + subdomain_covered:
    sys.stderr.write("校验失败：删除条目分类计数不闭合\n")
    sys.exit(1)

before_bytes = rule_bytes(domains)
after_bytes = rule_bytes(kept)
sys.stderr.write(
    "深度去重：%d 行 -> 唯一 %d -> 保留 %d（完全重复 %d，子域覆盖 %d）\n"
    % (raw_entries, before_entries, len(kept), exact_duplicates, subdomain_covered)
)
sys.stderr.write(
    "自动校验通过：删除样本 %d/%d 仍被父后缀命中，保留样本 %d/%d 无父级冗余\n"
    % (len(sample_removed), len(sample_removed), len(sample_kept), len(sample_kept))
)

with open(dedup_path, "w") as f:
    json.dump({
        "raw_entries": raw_entries,
        "before_entries": before_entries,
        "after_entries": len(kept),
        "removed_entries": removed_entries,
        "exact_duplicates": exact_duplicates,
        "subdomain_covered": subdomain_covered,
        "before_bytes": before_bytes,
        "after_bytes": after_bytes,
        "sample_removed_checked": len(sample_removed),
        "sample_removed_ok": len(sample_removed),
        "sample_kept_checked": len(sample_kept),
        "sample_kept_ok": len(sample_kept),
        "sample_removed_examples": sample_removed_examples,
    }, f, ensure_ascii=False)

with open(yaml_path, "w") as f:
    f.write("payload:\n")
    for d in sorted(kept):
        f.write("  - '+.%s'\n" % d)

# mosdns 文本版：与 mrs 来自同一份 kept 集合，每行一个裸域名。
# 头部注释便于追溯版本与来源；mosdns 的 adblock_set 会跳过 # 开头行。
with open(txt_path, "w") as f:
    f.write("#TITLE=ads-merged\n")
    f.write("#VER=%s\n" % os.environ.get("RULE_VER", os.environ.get("GITHUB_RUN_NUMBER", "local")))
    f.write("#URL=https://github.com/hello-yunshu/selfuse/releases/download/rules-latest/ads-merged.txt\n")
    f.write("#TOTAL_LINES=%d\n" % len(kept))
    for d in sorted(kept):
        f.write(d + "\n")
PY

# Loon 规则集（.lsr）：与 mrs/txt 同一份 domains 集合。
# Loon 订阅规则文件逐行写规则、行内不带策略（策略由配置里的 `URL,策略` 统一指定），
# 与 mrs 的 '+.domain' 语义一致，因此统一输出 DOMAIN-SUFFIX,<domain>。
# 无法用单个 DOMAIN-SUFFIX 表示的条目（空格、逗号、通配符）会被跳过并记录。
python3 - "$WORK/merged.yaml" "$WORK/ads-merged.lsr" "$WORK/ads-merged.list" "$WORK/lsr.json" <<'PY'
import json
import os
import re
import sys

yaml_path, lsr_path, list_path, meta_path = sys.argv[1:5]

# 规则值里出现这些字符就无法用一条 DOMAIN-SUFFIX 表达，跳过而不是产出歧义规则。
UNREPRESENTABLE = re.compile(r"[\s,*?]")

domains = set()
skipped = []
for line in open(yaml_path, "r", errors="replace"):
    t = line.strip()
    if not t.startswith("- "):
        continue
    t = t[2:].strip().strip("'\"").removeprefix("+.")
    if not t or "." not in t or UNREPRESENTABLE.search(t):
        skipped.append(t)
    else:
        domains.add(t)

ver = os.environ.get("RULE_VER", os.environ.get("GITHUB_RUN_NUMBER", "local"))
content = [
    "# NAME: ads-merged\n",
    "# VERSION: %s\n" % ver,
    "# REPO: https://github.com/hello-yunshu/selfuse\n",
    "# TOTAL: %d\n" % len(domains),
]
content.extend("DOMAIN-SUFFIX,%s\n" % d for d in sorted(domains))
# .lsr 与 .list 内容逐字节一致，只有扩展名不同（Loon 官方示例用 .list）。
for path in (lsr_path, list_path):
    with open(path, "w") as f:
        f.writelines(content)

with open(meta_path, "w") as f:
    json.dump({
        "entries": len(domains),
        "skipped": len(skipped),
        "skipped_rules": skipped,
        "skipped_sample": skipped[:50],
    }, f)

if skipped:
    sys.stderr.write("Loon 规则集跳过 %d 条无法表示的规则：%s\n"
                     % (len(skipped), ", ".join(skipped[:5])))
PY

mkdir -p "$(dirname "$OUT")"

# yaml -> mrs（convert-ruleset 的第二个参数是源格式）
"$MIHOMO" convert-ruleset domain yaml "$WORK/merged.yaml" "$WORK/ads-merged.mrs"

# 回读校验：把生成的 mrs 再解出来，与源集合逐条比对，防止转换丢条目或改写
"$MIHOMO" convert-ruleset domain mrs "$WORK/ads-merged.mrs" "$WORK/verify.list"
N="$(python3 - "$WORK/merged.yaml" "$WORK/verify.list" <<'PY'
import sys


def load_yaml(path):
    out = set()
    with open(path, "r", errors="replace") as f:
        for line in f:
            t = line.strip()
            if not t.startswith("- "):
                continue
            t = t[2:].strip().strip("'\"")
            if t.startswith("+."):
                t = t[2:]
            out.add(t)
    return out


def load_list(path):
    out = set()
    with open(path, "r", errors="replace") as f:
        for line in f:
            t = line.strip()
            if not t:
                continue
            if t.startswith("+."):
                t = t[2:]
            out.add(t)
    return out


src = load_yaml(sys.argv[1])
back = load_list(sys.argv[2])
if src != back:
    sys.stderr.write(
        "校验失败：mrs 回读与源集合不一致（源多 %d 条，回读多 %d 条）\n"
        % (len(src - back), len(back - src))
    )
    sys.exit(1)
sys.stdout.write("%d\n" % len(src))
PY
)"
echo "集合校验通过：$N 条完全一致"

# txt 校验：裸域名集合必须与 mrs 源集合逐条一致
python3 - "$WORK/merged.yaml" "$WORK/ads-merged.txt" <<'PY'
import sys

src = set()
with open(sys.argv[1], "r", errors="replace") as f:
    for line in f:
        t = line.strip()
        if t.startswith("- '"):
            src.add(t[3:-1].removeprefix("+."))

txt = set()
with open(sys.argv[2], "r", errors="replace") as f:
    for line in f:
        t = line.strip()
        if t and not t.startswith("#"):
            txt.add(t)

if src != txt:
    sys.stderr.write("校验失败：txt 与 mrs 源集合不一致（txt 少 %d 条，多 %d 条）\n"
                     % (len(src - txt), len(txt - src)))
    sys.exit(1)
sys.stderr.write("txt 校验通过：%d 条完全一致\n" % len(src))
PY

# lsr / list 校验：规则行集合 + 跳过集合必须与 mrs 源集合逐条一致，
# 且 .lsr 与 .list 必须逐字节相同（只允许扩展名不同）。
python3 - "$WORK/merged.yaml" "$WORK/ads-merged.lsr" "$WORK/ads-merged.list" "$WORK/lsr.json" <<'PY'
import json
import sys

src = set()
with open(sys.argv[1], "r", errors="replace") as f:
    for line in f:
        t = line.strip()
        if t.startswith("- '"):
            src.add(t[3:-1].removeprefix("+."))

meta = json.load(open(sys.argv[4]))
skipped = set(meta.get("skipped_rules", []))


def load_rules(path):
    out = set()
    with open(path, "r", errors="replace") as f:
        for line in f:
            t = line.strip()
            if not t or t.startswith("#"):
                continue
            prefix = "DOMAIN-SUFFIX,"
            if not t.startswith(prefix):
                sys.stderr.write("校验失败：%s 含非 DOMAIN-SUFFIX 行：%r\n" % (path, t))
                sys.exit(1)
            out.add(t[len(prefix):])
    return out


for name, path in (("lsr", sys.argv[2]), ("list", sys.argv[3])):
    got = load_rules(path)
    if src != (got | skipped):
        sys.stderr.write("校验失败：%s 与 mrs 源集合不一致（少 %d 条，多 %d 条）\n"
                         % (name, len(src - got - skipped), len((got | skipped) - src)))
        sys.exit(1)

if open(sys.argv[2], "rb").read() != open(sys.argv[3], "rb").read():
    sys.stderr.write("校验失败：.lsr 与 .list 内容不一致\n")
    sys.exit(1)

sys.stderr.write("lsr/list 校验通过：%d 条一致（跳过 %d 条），两文件逐字节相同\n"
                 % (len(load_rules(sys.argv[2])), meta.get("skipped", 0)))
PY

cp "$WORK/ads-merged.mrs" "$OUT"
cp "$WORK/ads-merged.txt" "$TXT_OUT"
cp "$WORK/ads-merged.lsr" "$LSR_OUT"
cp "$WORK/ads-merged.list" "$LIST_OUT"

if command -v sha256sum >/dev/null 2>&1; then
  SHA="$(sha256sum "$OUT" | awk '{print $1}')"
  TXT_SHA="$(sha256sum "$TXT_OUT" | awk '{print $1}')"
  LSR_SHA="$(sha256sum "$LSR_OUT" | awk '{print $1}')"
  LIST_SHA="$(sha256sum "$LIST_OUT" | awk '{print $1}')"
else
  SHA="$(shasum -a 256 "$OUT" | awk '{print $1}')"
  TXT_SHA="$(shasum -a 256 "$TXT_OUT" | awk '{print $1}')"
  LSR_SHA="$(shasum -a 256 "$LSR_OUT" | awk '{print $1}')"
  LIST_SHA="$(shasum -a 256 "$LIST_OUT" | awk '{print $1}')"
fi
BYTES="$(wc -c < "$OUT" | tr -d ' ')"
TXT_BYTES="$(wc -c < "$TXT_OUT" | tr -d ' ')"
TXT_LINES="$(awk '!/^#/{n++} END{print n+0}' "$TXT_OUT")"
LSR_BYTES="$(wc -c < "$LSR_OUT" | tr -d ' ')"
LSR_LINES="$(awk '!/^#/{n++} END{print n+0}' "$LSR_OUT")"
LSR_SKIPPED="$(python3 -c 'import json,sys;print(json.load(open(sys.argv[1]))["skipped"])' "$WORK/lsr.json")"
LSR_SKIPPED_SAMPLE="$(python3 -c 'import json,sys;print(json.dumps(json.load(open(sys.argv[1]))["skipped_sample"],ensure_ascii=False))' "$WORK/lsr.json")"
LIST_BYTES="$(wc -c < "$LIST_OUT" | tr -d ' ')"
LIST_LINES="$(awk '!/^#/{n++} END{print n+0}' "$LIST_OUT")"

DEDUP_JSON="$WORK/dedup.json"
dedup_field() {
  python3 -c 'import json,sys;print(json.load(open(sys.argv[1]))[sys.argv[2]])' "$DEDUP_JSON" "$1"
}
DEDUP_RAW="$(dedup_field raw_entries)"
DEDUP_BEFORE="$(dedup_field before_entries)"
DEDUP_AFTER="$(dedup_field after_entries)"
DEDUP_REMOVED="$(dedup_field removed_entries)"
DEDUP_EXACT="$(dedup_field exact_duplicates)"
DEDUP_COVERED="$(dedup_field subdomain_covered)"
DEDUP_BEFORE_BYTES="$(dedup_field before_bytes)"
DEDUP_AFTER_BYTES="$(dedup_field after_bytes)"
mkdir -p "$(dirname "$META")"

# 把来源清单一起写进 build.json，供 manifest 追溯
sources_json=""
for s in "${SRC[@]}"; do
  n="${s%%|*}"; r="${s#*|}"
  r="${r#*|}"; u="${r%%|*}"
  sources_json="$sources_json{\"name\":\"$n\",\"url\":\"$u\"},"
done
sources_json="[${sources_json%,}]"

cat > "$META" <<EOF
{
  "entries": $N,
  "bytes": $BYTES,
  "sha256": "$SHA",
  "txt_entries": $TXT_LINES,
  "txt_bytes": $TXT_BYTES,
  "txt_sha256": "$TXT_SHA",
  "lsr_entries": $LSR_LINES,
  "lsr_bytes": $LSR_BYTES,
  "lsr_sha256": "$LSR_SHA",
  "lsr_skipped": $LSR_SKIPPED,
  "lsr_skipped_sample": $LSR_SKIPPED_SAMPLE,
  "list_entries": $LIST_LINES,
  "list_bytes": $LIST_BYTES,
  "list_sha256": "$LIST_SHA",
  "list_skipped": $LSR_SKIPPED,
  "dedup_raw_entries": $DEDUP_RAW,
  "dedup_before_entries": $DEDUP_BEFORE,
  "dedup_after_entries": $DEDUP_AFTER,
  "dedup_removed_entries": $DEDUP_REMOVED,
  "dedup_exact_duplicates": $DEDUP_EXACT,
  "dedup_subdomain_covered": $DEDUP_COVERED,
  "dedup_before_bytes": $DEDUP_BEFORE_BYTES,
  "dedup_after_bytes": $DEDUP_AFTER_BYTES,
  "generated_at": "$(date -u +%Y-%m-%dT%H:%M:%SZ)",
  "sources": $sources_json
}
EOF

printf '完成 %s（%s 字节，%s 条，sha256 %s）\n' "$OUT" "$BYTES" "$N" "$SHA"
printf '完成 %s（%s 字节，%s 条，sha256 %s）\n' "$TXT_OUT" "$TXT_BYTES" "$TXT_LINES" "$TXT_SHA"
printf '完成 %s（%s 字节，%s 条，跳过 %s 条，sha256 %s）\n' "$LSR_OUT" "$LSR_BYTES" "$LSR_LINES" "$LSR_SKIPPED" "$LSR_SHA"
printf '完成 %s（%s 字节，%s 条，跳过 %s 条，sha256 %s）\n' "$LIST_OUT" "$LIST_BYTES" "$LIST_LINES" "$LSR_SKIPPED" "$LIST_SHA"
printf '深度去重：原始 %s 行 -> 唯一 %s -> 保留 %s（完全重复 %s，子域覆盖 %s；%s -> %s 字节）\n' \
  "$DEDUP_RAW" "$DEDUP_BEFORE" "$DEDUP_AFTER" "$DEDUP_EXACT" "$DEDUP_COVERED" "$DEDUP_BEFORE_BYTES" "$DEDUP_AFTER_BYTES"
