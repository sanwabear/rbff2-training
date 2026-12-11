@echo off
rem フォントインストール用のスクリプト呼出
rem Install the font only when it is in neither the system nor the user font directory.
if not exist "%windir%\Fonts\Noto Sans Mono CJK JP Bold.otf" if not exist "%LOCALAPPDATA%\Microsoft\Windows\Fonts\Noto Sans Mono CJK JP Bold.otf" cscript .\fonts\FontInstall.vbs "Noto Sans Mono CJK JP Bold.otf"
