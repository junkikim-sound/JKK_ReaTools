-- @description JKK Media Browser
-- @version 1.0.20
-- @changelog
--   Rebuild the folder-rename and missing-source popups on the shared borderless header/modal
--   pattern instead of a native titlebar.
--   Enforce a minimum window size on the standalone Cache Manager and the visualizer color
--   picker windows.
--   Route the local theme's color-blend math through a shared helper when JKK Shared is
--   installed, with an identical built-in fallback for standalone installs.
--   Simplify Cache & Data by hiding registered cache files and internal cache details.
--   Add background Delete all caches and Delete unused caches actions.
--   Check every database, including unselected and catalog-only libraries, before removing unused caches.
--   Keep caches referenced by another database or by media on disconnected drives.
--   Fix the undefined number() error in Dry Run and automatic cache quota planning.
--   Keep Dry Run, Clean up and the maximum cache size controls without exposing the cache file list.
--   Use English cache controls and messages, with a wrapped Korean tooltip for Delete unused caches.
-- @provides
--   [nomain] JKK_Import Metadata CSV Template.xlsx
--   [darwin64 nomain] ../Extensions/JKK_SQLite/bin/reaper_jkk_sqlite.dylib
--   [darwin-arm64 nomain] ../Extensions/JKK_SQLite/bin/reaper_jkk_sqlite.dylib
--   [darwin64 nomain] ../Extensions/JKK_SQLite/JKK_SQLite.ext
--   [darwin-arm64 nomain] ../Extensions/JKK_SQLite/JKK_SQLite.ext
--   [nomain] assets/icons/Icon_Favorite.png
--   [nomain] assets/icons/Icon_Folder_Database.png
--   [nomain] assets/icons/Icon_Folder_Project.png
--   [nomain] assets/icons/Icon_Lock_Off.png
--   [nomain] assets/icons/Icon_Lock_On.png
--   [nomain] assets/icons/Icon_Play_Loop.png
--   [nomain] assets/icons/Icon_Play_Play.png
--   [nomain] assets/icons/Icon_Play_Random.png
--   [nomain] assets/icons/Icon_Play_Reverse.png
--   [nomain] assets/icons/Icon_Refresh.png
--   [nomain] assets/icons/Icon_SameFolder.png
--   [nomain] assets/icons/Icon_Search.png
--   [nomain] assets/icons/Icon_Setting.png
--   [nomain] assets/icons/Icon_Window_Close.png
--   [nomain] assets/icons/Icon_Window_Maximize.png
--   [nomain] assets/icons/Icon_Window_PanelLayout_Top.png
--   [nomain] assets/icons/Icon_Window_PanelLayout.png
--   [nomain] assets/icons/Icon_Window_Restore.png
--   [nomain] assets/icons/JKK_Nav_Down.png
--   [nomain] assets/icons/JKK_Nav_Left.png
--   [nomain] assets/icons/JKK_Nav_Right.png
--   [nomain] assets/icons/JKK_Nav_Up.png
--   [nomain] assets/midi_instruments/JKK_MIDIPREVIEW_PIANO_C4.wav
--   [nomain] assets/midi_instruments/JKK_MIDIPREVIEW_SINEKEY_C4.wav
--   [nomain] assets/midi_instruments/JKK_MIDIPREVIEW_PLUCK_01_C4.wav
--   [nomain] assets/midi_instruments/JKK_MIDIPREVIEW_PLUCK_02_C4.wav
--   [nomain] assets/midi_instruments/JKK_MIDIPREVIEW_KOTO_C4.wav
--   [nomain] audio/midi_renderer.lua
--   [nomain] audio/preview.lua
--   [nomain] database/catalog/db_discovery.lua
--   [nomain] database/catalog/db_editor.lua
--   [nomain] database/catalog/filelist_parser.lua
--   [nomain] database/catalog/jkk_store.lua
--   [nomain] database/integration/native_integration.lua
--   [nomain] database/integration/reaper_ini_removal.lua
--   [nomain] database/integration/reaper_ini_writer.lua
--   [nomain] database/metadata/bit_depth_reader.lua
--   [nomain] database/metadata/column_config.lua
--   [nomain] database/metadata/csv_exchange.lua
--   [nomain] database/metadata/db_refresh.lua
--   [nomain] database/metadata/media_types.lua
--   [nomain] database/metadata/metadata_groups.lua
--   [nomain] database/metadata/metadata_reader.lua
--   [nomain] database/metadata/native_data_fields.lua
--   [nomain] database/metadata/user_column_tags.lua
--   [nomain] database/metadata/wav_writer.lua
--   [nomain] database/search/facets.lua
--   [nomain] database/search/folder_tree.lua
--   [nomain] database/search/indexer.lua
--   [nomain] database/search/query_parser.lua
--   [nomain] database/search/search.lua
--   [nomain] database/search/thesaurus.lua
--   [nomain] database/sqlite/bridge.lua
--   [nomain] database/sqlite/catalog_writes.lua
--   [nomain] database/sqlite/catalog.lua
--   [nomain] database/sqlite/filelist_codec.lua
--   [nomain] database/sqlite/filelist_export.lua
--   [nomain] database/sqlite/filelist_import.lua
--   [nomain] database/sqlite/foreign_catalog.lua
--   [nomain] database/sqlite/query.lua
--   [nomain] database/sqlite/result_set.lua
--   [nomain] database/sqlite/schema.lua
--   [nomain] database/sqlite/search_index.lua
--   [nomain] JKK_MediaBrowser_Core.lua
--   [main] JKK_MediaBrowser_Quit.lua
--   [main] JKK_MediaBrowser_Reveal_Source.lua
--   [nomain] native/audio_batch.lua
--   [win64 nomain] native/jkk_audio_batch.exe
--   [nomain] sausage/catalog_sync.lua
--   [nomain] sausage/grouping.lua
--   [nomain] sausage/job.lua
--   [nomain] sausage/naming.lua
--   [nomain] sausage/trash.lua
--   [nomain] sausage/writer.lua
--   [nomain] settings/cache_preferences.lua
--   [nomain] settings/layout_profiles.lua
--   [nomain] settings/left_sections.lua
--   [nomain] settings/reset.lua
--   [nomain] setup/dependencies.lua
--   [nomain] setup/extension_installer.lua
--   [nomain] setup/sha256.lua
--   [nomain] setup/wizard.lua
--   [nomain] sound_character/analyzer.lua
--   [nomain] sound_character/features.lua
--   [nomain] sound_character/service.lua
--   [nomain] sound_character/store.lua
--   [nomain] storage/backup_store.lua
--   [nomain] storage/cold_snapshot.lua
--   [nomain] storage/generated_reports.lua
--   [nomain] storage/paths.lua
--   [nomain] storage/user_data.lua
--   [nomain] ui/actions/arrange_dragdrop.lua
--   [nomain] ui/actions/daw_transfer.lua
--   [nomain] ui/actions/native_file_drag.lua
--   [nomain] ui/actions/open_parent_folder.lua
--   [nomain] ui/actions/send_peak_guard.lua
--   [nomain] ui/actions/source_reveal.lua
--   [nomain] ui/app.lua
--   [nomain] ui/components/cache_popup_anchor.lua
--   [nomain] ui/components/child_window_guard.lua
--   [nomain] ui/components/confirm_dialog.lua
--   [nomain] ui/components/list_clipper.lua
--   [nomain] ui/components/mini_popup.lua
--   [nomain] ui/components/splitter.lua
--   [nomain] ui/data/ucs_list.lua
--   [nomain] ui/database/cold_snapshot_writer.lua
--   [nomain] ui/database/database_update.lua
--   [nomain] ui/database/index_reload.lua
--   [nomain] ui/database/rescan_new_results.lua
--   [nomain] ui/i18n_ko.lua
--   [nomain] ui/i18n.lua
--   [nomain] ui/input/blank_selection_release.lua
--   [nomain] ui/input/shortcut_chords.lua
--   [nomain] ui/input/shortcuts.lua
--   [nomain] ui/input/wheel_sensitivity.lua
--   [nomain] ui/layout/display_settings.lua
--   [nomain] ui/layout/panel_anim.lua
--   [nomain] ui/layout/profile_controls.lua
--   [nomain] ui/layout/setup_layout.lua
--   [nomain] ui/layout/workspace_geometry.lua
--   [nomain] ui/media/artwork.lua
--   [nomain] ui/media/icons.lua
--   [nomain] ui/media/media_format.lua
--   [nomain] ui/media/monitor_fx.lua
--   [nomain] ui/metadata/csv_ui.lua
--   [nomain] ui/metadata/edit_actions.lua
--   [nomain] ui/model/browser_model.lua
--   [nomain] ui/model/sqlite_engine.lua
--   [nomain] ui/navigation/middle_ellipsis.lua
--   [nomain] ui/navigation/miller_model.lua
--   [nomain] ui/navigation/miller_view.lua
--   [nomain] ui/navigation/nav_layout.lua
--   [nomain] ui/navigation/top_panel.lua
--   [nomain] ui/notifications/job_result_notice.lua
--   [nomain] ui/panels/bottom.lua
--   [nomain] ui/panels/center.lua
--   [nomain] ui/panels/center/character_controls.lua
--   [nomain] ui/panels/center/proportional_columns.lua
--   [nomain] ui/panels/center/result_marquee.lua
--   [nomain] ui/panels/center/result_random.lua
--   [nomain] ui/panels/center/result_sort.lua
--   [nomain] ui/panels/center/result_waveform.lua
--   [nomain] ui/panels/center/results_fallback_paging.lua
--   [nomain] ui/panels/center/results_scrollbar.lua
--   [nomain] ui/panels/center/sound_map.lua
--   [nomain] ui/panels/left.lua
--   [nomain] ui/panels/left/collections_store.lua
--   [nomain] ui/panels/left/collections.lua
--   [nomain] ui/panels/left/create_database_name.lua
--   [nomain] ui/panels/left/favorites_store.lua
--   [nomain] ui/panels/left/favorites.lua
--   [nomain] ui/panels/left/folder_aliases.lua
--   [nomain] ui/panels/left/folder_search_aliases.lua
--   [nomain] ui/panels/left/hearing_session.lua
--   [nomain] ui/panels/left/history.lua
--   [nomain] ui/panels/right.lua
--   [nomain] ui/panels/topbar.lua
--   [nomain] ui/project/current_project.lua
--   [nomain] ui/project/media_bay.lua
--   [nomain] ui/project/source_replace.lua
--   [nomain] ui/project/find_usage.lua
--   [nomain] ui/project/missing_candidates.lua
--   [nomain] ui/search/chips.lua
--   [nomain] ui/search/navigation.lua
--   [nomain] ui/search/path_breadcrumb.lua
--   [nomain] ui/search/suggestion_row_style.lua
--   [nomain] ui/search/suggestions.lua
--   [nomain] ui/search/tabs.lua
--   [nomain] ui/search/ucs_popup.lua
--   [nomain] ui/selection_profiler.lua
--   [nomain] ui/shell/resident_bridge.lua
--   [nomain] ui/shell/search_bridge.lua
--   [nomain] ui/shell/startup_init.lua
--   [nomain] ui/shell/startup_loading_view.lua
--   [nomain] ui/shell/startup_splash.lua
--   [nomain] ui/state/session_state.lua
--   [nomain] ui/theme/media_theme.lua
--   [nomain] ui/theme/peak_colors.lua
--   [nomain] ui/theme/viz_colors.lua
--   [nomain] ui/theme/theme_bridge.lua
--   [nomain] ui/theme/theme_palette.lua
--   [nomain] ui/window/chrome.lua
--   [nomain] ui/window/focus_return.lua
--   [nomain] ui/window/focus.lua
--   [nomain] ui/window/layer.lua
--   [nomain] ui/window/monitor.lua
--   [nomain] ui/window/safety.lua
--   [nomain] ui/window/viewport_safe.lua
--   [nomain] ui/windows/column_manager.lua
--   [nomain] ui/windows/database_manager.lua
--   [nomain] ui/windows/db_integration.lua
--   [nomain] ui/windows/sausage_merge.lua
--   [nomain] ui/windows/settings_cache.lua
--   [nomain] ui/windows/settings_general.lua
--   [nomain] ui/windows/settings_midi.lua
--   [nomain] ui/windows/settings_shortcuts.lua
--   [nomain] ui/windows/settings_system.lua
--   [nomain] ui/windows/settings_table.lua
--   [nomain] ui/windows/settings_theme.lua
--   [nomain] ui/windows/settings_thesaurus.lua
--   [nomain] ui/windows/settings.lua
--   [nomain] ui/windows/viz_colors.lua
--   [nomain] visualizer/cache/cache_manager.lua
--   [nomain] visualizer/cache/cache_policy.lua
--   [nomain] visualizer/cache/cache_registry.lua
--   [nomain] visualizer/cache/spectrogram_cache.lua
--   [nomain] visualizer/core/engine.lua
--   [nomain] visualizer/core/peak_rebuild.lua
--   [nomain] visualizer/core/region_peak_autobuild.lua
--   [nomain] visualizer/core/renderer.lua
--   [nomain] visualizer/core/variations.lua
--   [nomain] visualizer/core/waveform.lua
--   [nomain] visualizer/midi/piano_roll.lua
--   [nomain] visualizer/spectrogram/fft.lua
--   [nomain] visualizer/spectrogram/spectrogram.lua
--   [nomain] visualizer/spectrogram/wav_reader.lua
--   [nomain] assets/icons/Icon_CSV_Export.png
--   [nomain] assets/icons/Icon_CSV_Import.png
--   [nomain] assets/icons/Icon_Search_Split_On.png
--   [nomain] assets/icons/Icon_Search_Split_Off.png
--   [nomain] assets/icons/Icon_Favorite_Delete.png
--   [nomain] assets/icons/Icon_Galaxy_View.png
--   [nomain] assets/icons/Icon_Table_View.png
--   [nomain] assets/icons/Icon_Viz_Colors.png
--   [nomain] audio/unreal_source.lua
--   [nomain] audio/unreal_asset_class.lua
--   [nomain] ui/project/unreal_catalog.lua
--   [nomain] ui/project/unreal_project.lua
--   [nomain] ui/project/unreal_folders.lua
--   [nomain] native/unreal_extract.lua
--   [win64 nomain] native/jkk_unreal_extract.exe
--   [nomain] assets/icons/Icon_Folder_Unreal.png
--   [main] JKK_Cache_Manager.lua
-- @author Junki Kim
-- @about
--   Sound library browser for REAPER. Requires JKK Shared and ReaImGui.
--   The startup wizard also checks SWS, js_ReaScriptAPI, JKK SQLite and JKK FileDrag.

-- JKK Media Browser | USER-FACING FAST OPEN / HIDE action
-- Bind your REAPER shortcut to THIS short-lived action, not the resident core.
-- Opening or hiding the browser is a UI action, so suppress REAPER automatic undo.
if reaper.defer then reaper.defer(function() end) end
local source=debug.getinfo(1,'S').source or ''
local file=source:match('^@(.+)$')
local dir=file and file:match('^(.*)[/\\][^/\\]+$')
if not dir then
  reaper.ShowMessageBox('Could not locate JKK Media Browser folder.','JKK Media Browser',0)
  return
end
-- This fallback also runs when the Shared package cannot be loaded.
local shared_ok, shared_deps = pcall(dofile, dir .. "/../JKK_Shared/Modules/JKK_Dependencies.lua")
if shared_ok and type(shared_deps) == "table" and type(shared_deps.init_shared) == "function" then
    local ok, ready = pcall(shared_deps.init_shared, "mediabrowser", file)
    shared_ok = ok and ready and (tonumber(shared_deps.settings_version) or 0) >= 3
else
    shared_ok = false
end
if not shared_ok then
    package.path = dir .. "/?.lua;" .. dir .. "/?/init.lua;" .. package.path
    local shown, verdict = pcall(function()
        return require("setup.wizard").startup(reaper, { script_dir = dir, shared_failed = true })
    end)
    if shown and verdict == "stop" then return end
    local ko = reaper.GetExtState("JKK_ReaTools", "language") == "ko"
    local message = ko and "ReaPack에서 JKK Shared를 설치, 업데이트 또는 재설치한 뒤 다시 실행하세요."
        or "Install, update, or reinstall JKK Shared in ReaPack, then run this action again."
    if reaper.ReaPack_BrowsePackages then
        local question = ko and "\n\nReaPack에서 JKK Shared를 검색할까요?" or "\n\nSearch for JKK Shared in ReaPack?"
        if reaper.ShowMessageBox(message .. question, "JKK Shared", 4) == 6 then
            reaper.ReaPack_BrowsePackages("JKK Shared")
        end
    else
        local guide = ko and "\n\nhttps://reapack.com/에서 ReaPack을 설치하고 Extensions → ReaPack → Import repositories에 아래 주소를 등록하세요."
            or "\n\nInstall ReaPack from https://reapack.com/ and add the URL below in Extensions → ReaPack → Import repositories."
        reaper.ShowMessageBox(message .. guide .. "\nhttps://raw.githubusercontent.com/junkikim-sound/JKK_ReaTools/master/index.xml", "JKK Shared", 0)
    end
    return
end
package.path=dir..'/?.lua;'..dir..'/?/init.lua;'..package.path
local ok,bridge=pcall(require,'ui.shell.resident_bridge')
if not ok then
  reaper.ShowMessageBox('Could not load JKK Media Browser: '..tostring(bridge),'JKK Media Browser',0)
  return
end
local path=dir..'/JKK_MediaBrowser_Core.lua'
local success,reason=bridge.launch(reaper,path)
if not success then
  reaper.ShowMessageBox(tostring(reason),'JKK Media Browser',0)
end
