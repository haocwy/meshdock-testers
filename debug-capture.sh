#!/bin/bash
# 诊断采集：装包 → 开 App → 每隔几秒截图 + 记 logcat → 退出抓崩溃 → 收集环境信息。
# 所有产物落 debug-out/（在 runner 上不外传，最后统一加密上传）。
set -u
mkdir -p debug-out
adb wait-for-device
adb shell settings put global window_animation_scale 0
adb shell settings put global transition_animation_scale 0
adb shell settings put global animator_duration_scale 0
adb shell settings put system font_scale "${FONT_SCALE:-1.0}"

echo "== 环境信息"
adb shell getprop ro.build.version.sdk > debug-out/env.txt 2>&1
adb shell dumpsys package com.google.android.webview 2>/dev/null | grep -E "versionName|versionCode" | head -4 >> debug-out/env.txt
adb shell dumpsys package com.android.chrome 2>/dev/null | grep -E "versionName" | head -2 >> debug-out/env.txt

echo "== 装包"
adb install -r app.apk > debug-out/install.txt 2>&1 || { echo "装包失败"; cat debug-out/install.txt; exit 1; }

echo "== 开 App"
adb logcat -c
adb shell monkey -p com.meshdock.mobile -c android.intent.category.LAUNCHER 1 > /dev/null 2>&1
sleep 6
adb exec-out screencap -p > debug-out/01-first-launch.png
sleep 4
adb exec-out screencap -p > debug-out/02-after-10s.png
# 点右上角加号开新建弹层：弹层正好能验证字段的无障碍名、主按钮是否被系统导航条盖住
# （两条 AI 测试发现）。WebView 的无障碍树展开是概率性的（测试框架自己的 dump 也深浅交替），
# 连打五次 dump 拼出一次深树
adb shell input tap 1004 220
sleep 2
adb exec-out screencap -p > debug-out/05-create-sheet.png
# 弹层滚到底再截一张：验证「确定」主按钮是否完整露在系统导航条之上
adb shell input swipe 540 1500 540 500 300
adb shell input swipe 540 1500 540 500 300
sleep 1
adb exec-out screencap -p > debug-out/06-sheet-scrolled.png

# 点进输入框拉起键盘：验证弹层随键盘避让（「确定」被键盘盖是两轮 AI 测试的硬伤），
# MeshDockInsets 日志同时给出注入的三个变量值。点哪个框从界面树取坐标（固定坐标
# 会被弹层滚动位置带偏，实测点空过）；第一张树常是只有外壳的浅树，五张里挑有输入框的
ED=""
for f in debug-out/window_dump-1.xml debug-out/window_dump-2.xml debug-out/window_dump-3.xml debug-out/window_dump-4.xml debug-out/window_dump-5.xml; do
  ED=$(grep -o '<node[^>]*class="android.widget.EditText"[^>]*bounds="[^"]*"' "$f" 2>/dev/null | head -1)
  [ -n "$ED" ] && break
done
XY=$(echo "$ED" | grep -o 'bounds="[^"]*"' | grep -o '[0-9]\+' | head -4)
if [ "$(echo "$XY" | wc -l)" -eq 4 ]; then
  set -- $XY
  adb shell input tap $(( ($1 + $3) / 2 )) $(( ($2 + $4) / 2 ))
fi
sleep 2
adb exec-out screencap -p > debug-out/07-keyboard.png
adb shell uiautomator dump > debug-out/uiautomator-07.txt 2>&1
adb exec-out cat /sdcard/window_dump.xml > debug-out/window_dump-kb.xml 2>/dev/null || true
for i in 1 2 3 4 5; do
  adb shell uiautomator dump > debug-out/uiautomator-02.txt 2>&1
  adb exec-out cat /sdcard/window_dump.xml > debug-out/window_dump-$i.xml 2>/dev/null || true
  sleep 2
done

echo "== 退出到桌面抓崩溃"
adb shell input keyevent KEYCODE_HOME
sleep 4
adb exec-out screencap -p > debug-out/03-after-home.png

echo "== 划掉任务触发进程销毁（AI 测试的退出崩溃发生在这条路径上）"
adb shell input keyevent KEYCODE_APP_SWITCH
sleep 2
# 最近任务里把卡片划走：触发 onDestroy 走完整销毁流程
adb shell input swipe 540 900 540 200 200
sleep 1
adb shell input keyevent KEYCODE_HOME
sleep 4
adb exec-out screencap -p > debug-out/03b-after-destroy.png

echo "== 收 logcat（白屏期 JS 异常和退出崩溃都在这里）"
adb logcat -d > debug-out/logcat-full.txt 2>&1
grep -E "chromium|WebView|Console|FORTIFY|DEBUG|libc|meshdock|AndroidRuntime|CRASH" debug-out/logcat-full.txt > debug-out/logcat-key.txt 2>/dev/null || true

echo "== 崩溃墓碑（tombstone 里的函数级堆栈；模拟器 SELinux 拦了 crash_dump 往 logcat 写）"
adb bugreport debug-out/bugreport.zip > debug-out/bugreport.txt 2>&1 || true
adb exec-out cat /data/tombstones/tombstone_00 > debug-out/tombstone_00.txt 2>/dev/null || true

echo "== 再开一次 App 看是不是必现"
adb shell monkey -p com.meshdock.mobile -c android.intent.category.LAUNCHER 1 > /dev/null 2>&1
sleep 8
adb exec-out screencap -p > debug-out/04-second-launch.png
adb shell uiautomator dump > debug-out/uiautomator-04.txt 2>&1
adb exec-out cat /sdcard/window_dump.xml > debug-out/window_dump-04.xml 2>/dev/null || true
adb logcat -d > debug-out/logcat-second.txt 2>&1

echo "采集完成"; ls -la debug-out/ | tail -12
