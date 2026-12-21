# selfuse

自用配置与规则集。

## 广告拦截合并集（ads-merged）

每日自动构建（`.github/workflows/ads-merged.yml`），合并 8 个上游广告规则集，产物发布在固定 Release `rules-latest`，版本与校验信息见 `rules/manifest.json`。

### jsDelivr 镜像

适用于任意支持按 URL 拉取规则集的客户端，四个产物全部有镜像：

- `https://cdn.jsdelivr.net/gh/hello-yunshu/selfuse@rules-dist/ads-merged.mrs`（mihomo / OpenClash rule-provider，`format: mrs`）
- `https://cdn.jsdelivr.net/gh/hello-yunshu/selfuse@rules-dist/ads-merged.txt`（纯域名文本）
- `https://cdn.jsdelivr.net/gh/hello-yunshu/selfuse@rules-dist/ads-merged.lsr`（`DOMAIN-SUFFIX` 规则集）
- `https://cdn.jsdelivr.net/gh/hello-yunshu/selfuse@rules-dist/ads-merged.list`（同 lsr，内容逐字节相同，仅扩展名不同）

四个文件是同一集合的不同格式，按客户端要求任选其一。

> `rules-dist` 是只含这四个产物文件的游离标签，每天由工作流强制更新，不挂在任何分支上；jsDelivr 对 `@rules-dist` 有最长约 12 小时 CDN 缓存，更新后工作流会主动 purge。

### Release 资产

固定下载地址（`rules-latest`）：

- `ads-merged.mrs`（mihomo / OpenClash rule-provider）：`https://github.com/hello-yunshu/selfuse/releases/download/rules-latest/ads-merged.mrs`
- `ads-merged.txt`（纯域名文本）：`https://github.com/hello-yunshu/selfuse/releases/download/rules-latest/ads-merged.txt`
- `ads-merged.lsr`：`https://github.com/hello-yunshu/selfuse/releases/download/rules-latest/ads-merged.lsr`
- `ads-merged.list`：`https://github.com/hello-yunshu/selfuse/releases/download/rules-latest/ads-merged.list`