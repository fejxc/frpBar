#!/bin/bash
#
# frpBar 构建脚本 —— 只依赖 Xcode Command Line Tools（swiftc），不需要 Xcode / xcodebuild。
#
# 用法:
#   ./build.sh                      编译 build/frpBar.app（生成图标 + ad-hoc 签名）
#   ./build.sh build                同上
#   ./build.sh --universal          编译 Universal（arm64 + x86_64）版本到 build/frpBar.app，并打包 zip + sha256 到 build/dist/
#   ./build.sh --zip                编译当前架构并打包 zip + sha256 到 build/dist/
#   ./build.sh --install            编译并安装到 ~/Applications/frpBar.app，然后启动
#   ./build.sh --selftest [参数…]    编译并运行 Sources/Core + Tests/main.swift 自检程序，额外参数原样转发
#   ./build.sh --icon               仅重新生成图标 (build/icon.iconset)
#
# 环境变量:
#   FRPBAR_ARCH=arm64|x86_64        指定单一目标架构（默认跟随当前机器）
#
#
set -euo pipefail
cd "$(dirname "$0")"

APP_NAME="frpBar"
BUNDLE_ID="com.sunyun.frpbar"
BUILD_DIR="build"
ICONSET="$BUILD_DIR/icon.iconset"
APP="$BUILD_DIR/$APP_NAME.app"
APP_BIN="$APP/Contents/MacOS/$APP_NAME"
APP_ICNS="$APP/Contents/Resources/AppIcon.icns"
INSTALL_PARENT="${HOME:-}/Applications"
INSTALL_PATH="$INSTALL_PARENT/$APP_NAME.app"
TARGET="arm64-apple-macos13.0"
SDK=""
BUILD_ARCH="${FRPBAR_ARCH:-$(uname -m)}"
DIST_DIR="$BUILD_DIR/dist"

log() { printf '[frpBar] %s\n' "$*"; }
die() { printf '[frpBar] 错误: %s\n' "$*" >&2; exit 1; }

usage() {
  cat <<EOF
用法: ./build.sh [模式] [额外参数…]
  build | (无参数)      编译 build/frpBar.app（生成图标 + ad-hoc 签名）
  --universal | universal 编译 Universal（arm64 + x86_64）版本，并打包 zip + sha256 到 build/dist/
  --zip | zip          编译当前架构并打包 zip + sha256 到 build/dist/
  --install | install   编译并安装到 ~/Applications/frpBar.app，然后启动
  --selftest | selftest 编译并运行 Sources/Core + Tests/main.swift 自检程序（额外参数原样转发）
  --icon | icon         仅重新生成图标 (build/icon.iconset)
  --help | -h           显示本帮助

环境变量: FRPBAR_ARCH=arm64|x86_64 指定单一目标架构（默认跟随当前机器）
EOF
}

# 安装/删除目标只允许是 ~/Applications/frpBar.app；HOME 为空、为 "/" 或不是绝对路径时直接报错。
check_install_target() {
  local home="${HOME:-}"
  if [[ -z "$home" || "$home" == "/" || "$home" != /* ]]; then
    die "HOME 异常（${home:-<未设置>}），拒绝安装到 $INSTALL_PATH"
  fi
  if [[ "$INSTALL_PATH" != "$home/Applications/frpBar.app" ]]; then
    die "安装路径异常: $INSTALL_PATH"
  fi
}

# 只允许删除脚本自己管理的两个路径；路径为空、为 "/" 或不在白名单内时直接报错退出。
safe_rm_rf() {
  local path="$1"
  if [[ -z "$path" || "$path" == "/" ]]; then
    die "safe_rm_rf: 拒绝删除空路径或根目录"
  fi
  case "$path" in
    "$ICONSET") ;;
    "$INSTALL_PATH") check_install_target ;;
    *) die "safe_rm_rf: 拒绝删除未授权的路径: $path" ;;
  esac
  if [[ -e "$path" ]]; then rm -rf "$path"; fi
  return 0
}

need() { command -v "$1" >/dev/null 2>&1 || die "缺少工具: $1"; }

check_tools() {
  need swiftc
  need swift
  need xcrun
  need iconutil
  need sips
  need plutil
  need codesign
  need lipo
  SDK="$(xcrun --sdk macosx --show-sdk-path 2>/dev/null || true)"
  if [[ -z "$SDK" || ! -d "$SDK" ]]; then
    die "找不到 macOS SDK，请先安装 Command Line Tools: xcode-select --install"
  fi
}

# 列出某目录下的 .swift 文件到全局数组 SOURCE_FILES（无匹配时为空数组，而不是字面的 "*.swift"）。
collect_sources() {
  local dir="$1"
  SOURCE_FILES=()
  shopt -s nullglob
  SOURCE_FILES=("$dir"/*.swift)
  shopt -u nullglob
  if [[ ${#SOURCE_FILES[@]} -eq 0 ]]; then
    die "$dir 下没有 .swift 文件"
  fi
}

# 生成 build/icon.iconset 并校验每个 PNG 的像素尺寸（iconutil 对尺寸要求很严格）。
make_icon() {
  mkdir -p "$BUILD_DIR"
  safe_rm_rf "$ICONSET"
  log "生成图标 -> $ICONSET"
  swift scripts/make-icon.swift "$BUILD_DIR"
  local entry name expected actual
  for entry in icon_16x16.png:16 icon_16x16@2x.png:32 icon_32x32.png:32 icon_32x32@2x.png:64 \
               icon_128x128.png:128 icon_128x128@2x.png:256 icon_256x256.png:256 \
               icon_256x256@2x.png:512 icon_512x512.png:512 icon_512x512@2x.png:1024; do
    name="${entry%%:*}"
    expected="${entry##*:}"
    [[ -s "$ICONSET/$name" ]] || die "图标缺失: $ICONSET/$name"
    actual="$(sips -g pixelWidth "$ICONSET/$name" | awk '/pixelWidth/ { print $2 }')"
    [[ "$actual" == "$expected" ]] || die "图标尺寸错误: $name 应为 ${expected}px，实际 ${actual}px"
  done
}

write_icns() {
  iconutil -c icns "$ICONSET" -o "$1"
}

# 用指定架构把全部源码编译到 $2。
compile_slice() {
  local arch="$1" out="$2"
  local target="$arch-apple-macos13.0"
  log "编译 ${#CORE_FILES[@]} 个 Core + ${#APP_FILES[@]} 个 App 文件 (-O, -target $target) ..."
  swiftc -O -parse-as-library -target "$target" -sdk "$SDK" \
    "${CORE_FILES[@]}" "${APP_FILES[@]}" -o "$out"
}

compile_app() {
  check_tools
  collect_sources "Sources/Core"
  CORE_FILES=("${SOURCE_FILES[@]}")
  collect_sources "Sources/App"
  APP_FILES=("${SOURCE_FILES[@]}")

  mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
  cp Resources/Info.plist "$APP/Contents/Info.plist"
  plutil -lint "$APP/Contents/Info.plist" >/dev/null
  printf 'APPL?????' > "$APP/Contents/PkgInfo"

  make_icon
  write_icns "$APP_ICNS"

  if [[ "$BUILD_ARCH" == "universal" ]]; then
    compile_slice arm64 "$BUILD_DIR/frpBar-arm64"
    compile_slice x86_64 "$BUILD_DIR/frpBar-x86_64"
    lipo -create "$BUILD_DIR/frpBar-arm64" "$BUILD_DIR/frpBar-x86_64" -output "$APP_BIN"
    log "已合并 Universal 二进制: $(lipo -info "$APP_BIN")"
  else
    compile_slice "$BUILD_ARCH" "$APP_BIN"
  fi

  codesign --force --deep --sign - "$APP"
  codesign --verify --deep --strict "$APP" || die "签名校验失败: $APP"
  log "完成: $(pwd)/$APP"
}

# 打包 build/frpBar.app 为 build/dist/frpBar-<版本>-macos-<架构>.zip 并生成 sha256。
package_app() {
  compile_app
  local version arch_label stem
  version="$(plutil -extract CFBundleShortVersionString raw "$APP/Contents/Info.plist")"
  if [[ "$BUILD_ARCH" == "universal" ]]; then arch_label="universal"; else arch_label="$BUILD_ARCH"; fi
  stem="frpBar-$version-macos-$arch_label"
  mkdir -p "$DIST_DIR"
  rm -f "$DIST_DIR/$stem.zip" "$DIST_DIR/$stem.zip.sha256"
  # --norsrc: 不把扩展属性写成 ._* 文件，zip 在非 macOS 工具里解压也干净。
  ditto -c -k --keepParent --norsrc "$APP" "$DIST_DIR/$stem.zip"
  (cd "$DIST_DIR" && LC_ALL=C shasum -a 256 "$stem.zip" > "$stem.zip.sha256")
  log "已打包: $(pwd)/$DIST_DIR/$stem.zip (+ .sha256)"
}

install_app() {
  check_install_target
  compile_app
  mkdir -p "$INSTALL_PARENT"
  quit_running_app
  safe_rm_rf "$INSTALL_PATH"
  ditto "$APP" "$INSTALL_PATH"
  xattr -dr com.apple.quarantine "$INSTALL_PATH" 2>/dev/null || true
  codesign --verify --deep --strict "$INSTALL_PATH" || die "安装后的签名校验失败: $INSTALL_PATH"
  open "$INSTALL_PATH"
  log "已安装并启动: $INSTALL_PATH"
}

# 先让运行中的实例自行退出，仍在运行再按进程名结束。
# 注意: AppleScript 对未运行的 app 发 quit 会把它启动起来，所以先用 pgrep 判断。
quit_running_app() {
  if pgrep -x "$APP_NAME" >/dev/null 2>&1; then
    log "正在退出运行中的 $APP_NAME ..."
    osascript -e "tell application id \"$BUNDLE_ID\" to quit" >/dev/null 2>&1 || true
    local i
    for i in 1 2 3 4 5 6 7 8 9 10; do
      pgrep -x "$APP_NAME" >/dev/null 2>&1 || break
      sleep 0.2
    done
  fi
  pkill -x "$APP_NAME" 2>/dev/null || true
  sleep 1
}

run_selftest() {
  check_tools
  collect_sources "Sources/Core"
  if [[ ! -f Tests/main.swift ]]; then
    die "缺少 Tests/main.swift"
  fi
  local test_files=()
  shopt -s nullglob
  test_files=(Tests/*.swift)
  shopt -u nullglob
  mkdir -p "$BUILD_DIR"
  log "编译自检程序 ${BUILD_DIR}/selftest ..."
  # 不加 -parse-as-library: Tests/main.swift 使用顶层代码；其余 Tests/*.swift 只能定义函数/类型。
  swiftc -O -target "$(uname -m)-apple-macos13.0" -sdk "$SDK" "${SOURCE_FILES[@]}" "${test_files[@]}" -o "$BUILD_DIR/selftest"
  log "运行: ${BUILD_DIR}/selftest $*"
  "${BUILD_DIR}/selftest" "$@"
}

icon_only() {
  check_tools
  make_icon
  if [[ -d "$APP/Contents/Resources" ]]; then
    write_icns "$APP_ICNS"
    codesign --force --deep --sign - "$APP"
    log "已更新 $APP_ICNS 并重新签名"
  fi
  log "图标已生成: $(pwd)/$ICONSET"
}

main() {
  local mode="${1:-build}"
  if [[ $# -gt 0 ]]; then shift; fi
  case "$mode" in
    build) compile_app ;;
    universal|--universal) BUILD_ARCH="universal"; package_app ;;
    zip|--zip) package_app ;;
    install|--install) install_app ;;
    selftest|--selftest) run_selftest "$@" ;;
    icon|--icon) icon_only ;;
    -h|--help|help) usage ;;
    *) usage >&2; die "未知参数: $mode" ;;
  esac
}

main "$@"
