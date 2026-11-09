# 项目约定（给自动化代理）

- **不要创建或推送 git tag**，除非用户在当次明确要求发版。修改完成后只做
  commit / push 到 `main` 即可。GitHub Actions 只在推送 `v*` tag 时构建，
  这样做是为了避免过度构建。此为用户永久要求。
- 版本号（`pubspec.yaml` 的 `version`）**可以正常提升并提交**；受限制的只是
  “打 tag”。不要为了不发版而保留旧版本号。
- 本地验证优先用本地编译，不要用打 tag 的方式触发 CI。
- Windows 本地打包：`pwsh -File tool/build_windows.ps1`；
  macOS：`bash tool/build_macos.sh`。
