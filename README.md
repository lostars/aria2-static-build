# aria2 静态构建

| 目标 | 架构 | Release 资产命名 | 链接方式 |
| --- | --- | --- | --- |
| Linux | x64、arm64 | `aria2-<版本>-linux-<架构>.tar.gz` | musl 完全静态链接 |
| macOS 15+ | x64、arm64 | `aria2-<版本>-macos-<架构>.tar.gz` | 第三方库静态链接，使用 macOS 系统库 |
| Windows 10+ | x64、arm64 | `aria2-<版本>-windows-<架构>.zip` | 第三方库静态链接，使用系统 DLL 和 UCRT |

`x64` 对应 AMD64。三种平台都将第三方库从源码编译到各自的独立目录。Linux 和 macOS 的 OpenSSL 将 `legacy` provider 编入 `libcrypto`，HTTPS 默认使用 OpenSSL 读取系统证书，可通过 `--ca-certificate` 指定证书文件。Windows 由 LLVM-MinGW 交叉编译，使用系统 WinTLS。构建检查六个目标的架构、动态依赖和版本。两个 Windows 归档还会在对应架构的 runner 解压并测试 HTTPS 下载。 [OpenSSL provider 构建规则](https://github.com/openssl/openssl/blob/openssl-3.5.9/providers/build.info)

## 手动构建和发布

将工作流放到 GitHub 仓库的默认分支。在 **Actions → Build and publish aria2 → Run workflow** 输入上游版本，例如 `1.37.0`。六个目标构建及检查通过后，同一次运行会为构建提交发布 GitHub Release。

首次发布使用 `v1.37.0`，重复发布使用 `v1.37.0+build.<运行 ID>.<尝试次数>`。每次发布保留独立的 Release，Release Notes 记录 UTC 发布时间。归档名称始终只包含上游版本、系统和架构。

归档名称使用 mise 识别的系统名和架构名，解压后可执行文件位于 `bin/`。 [mise GitHub backend](https://mise.jdx.dev/dev-tools/backends/github.html)

## Homebrew 后台服务

在独立 tap 仓库维护 `aria2.rb` 的 `version`、`release_tag` 和四个归档对应的 SHA-256，并将 `OWNER/REPO` 替换为发布静态归档的仓库。Formula 直接安装 Linux 或 macOS 的预编译 `aria2c`。

```sh
brew install OWNER/TAP/aria2
brew services start OWNER/TAP/aria2
```

RPC 默认通过 `http://127.0.0.1:6800/jsonrpc` 提供服务。首次安装会生成随机 `rpc-secret`，保存在 `$(brew --prefix)/etc/aria2/aria2.conf`。下载文件与会话保存在 `$(brew --prefix)/var/aria2/`，服务日志位于 `$(brew --prefix)/var/log/aria2/`。修改配置后执行 `brew services restart OWNER/TAP/aria2`。

## 本地构建

归档保存在 `build/dist/`。Linux 工作流使用对应架构的 Alpine chroot 提供 musl 工具链。本地可在 Alpine 3.23 中以 root 安装构建工具，再运行脚本。ARM64 使用参数 `arm64`。 [Linux 静态构建参考](https://github.com/abcfy2/aria2-static-build/blob/main/build.sh)

```sh
apk add --no-cache bash binutils build-base ca-certificates cmake curl linux-headers perl pkgconf xz
bash scripts/build.sh 1.37.0 linux x64
```

macOS 使用 Xcode SDK 和 Homebrew 提供的构建工具。在 Intel Mac 上将 `arm64` 换成 `x64`。 [aria2 上游 macOS 构建规则](https://github.com/aria2/aria2/blob/master/makerelease-osx.mk)

```sh
brew install cmake pkgconf
bash scripts/build.sh 1.37.0 macos arm64
```

Windows 构建使用 x86_64 Ubuntu，需有常用构建工具、CMake、`pkg-config`、`curl` 和 `zip`。脚本会下载支持 x64 和 ARM64 目标的 LLVM-MinGW。两种架构只需切换最后一个参数。 [MinGW 静态构建参考](https://github.com/abcfy2/aria2-static-build/blob/main/.github/workflows/build_and_release.yml)

```sh
bash scripts/build.sh 1.37.0 windows arm64
```
