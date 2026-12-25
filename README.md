# 阅读 Gnoix 插件

基于 [rottenpen/ios-novel](https://github.com/rottenpen/ios-novel)「半页」（上游 commit b9cae0f）改的 Gnoix 插件：JSON 书源导入、多源搜索、书架、翻页阅读、离线缓存，另加本地 TXT/EPUB 导入与系统 TTS 听书。界面按书架/发现分段 + 小房子胶囊导航。

## 书源（永久链接）

364 个书源，复制下面链接在阅读里导入，链接永久有效、不会过期：

```
https://raw.githubusercontent.com/dlyuanfen/yuedu/main/book-sources.json
```

许可证：GPL-3.0（见 Resources/Licenses），改版同协议开源。

构建：GitHub Actions（macos-15）自动构建，产物 artifact `banye-gnoixplugin` 与 `yuedu-ipa`（1.5.7，分页铺满+页脚内缩）。

<!-- retrigger 1.5.7 runner capacity 2 -->

<!-- retrigger 1.6.8 runner capacity -->
