# selfuse

自用配置与规则集。

## 广告拦截合并集（ads-merged）

每日自动构建（`.github/workflows/ads-merged.yml`），合并 8 个上游广告规则集，产物发布在固定 Release `rules-latest`，版本与校验信息见 `rules/manifest.json`。

### jsDelivr 镜像（Loon 订阅用）

Loon「订阅规则」中添加，策略选 REJECT：

- `https://cdn.jsdelivr.net/gh/hello-yunshu/selfuse@rules-dist/ads-merged.lsr`
- `https://cdn.jsdelivr.net/gh/hello-yunshu/selfuse@rules-dist/ads-merged.list`

两者内容逐字节相同（`DOMAIN-SUFFIX`，行内不带策略），仅扩展名不同。

> `rules-dist` 是只含这两个产物文件的游离标签，每天由工作流强制更新，不挂在任何分支上；jsDelivr 对 `@rules-dist` 有最长约 12 小时 CDN 缓存，更新后工作流会主动 purge。

### Release 资产（OpenClash / mosdns 用）

- OpenClash / mihomo rule-provider：`https://github.com/hello-yunshu/selfuse/releases/download/rules-latest/ads-merged.mrs`
- mosdns adblock_set：`https://github.com/hello-yunshu/selfuse/releases/download/rules-latest/ads-merged.txt`
- Loon：`https://github.com/hello-yunshu/selfuse/releases/download/rules-latest/ads-merged.lsr`（或上面的 jsDelivr 地址）
