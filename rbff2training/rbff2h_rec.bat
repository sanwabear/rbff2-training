@echo off
set RBFF2_REC_FRAMES=600
@call mame_call.bat rbff2h -plugin rbff2training,data,layout -nonvram_save -override_artwork rbff2h -artwork_crop -autoboot_script plugins\rbff2training\rec\recorder.lua %*
@pause
