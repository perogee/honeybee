set(HONEYBEE_VERSION "0.1.0" CACHE STRING "Version of the app")

set(SOURCES
    app_settings.mm
    banner_view.mm
    cell_settings.mm
    cheat_list.mm
    color_disc.mm
    controller_input.mm
    controls_view.mm
    diagnostics.mm
    dialog.mm
    editor_view.mm
    font_list.mm
    fonts.mm
    game_options.mm
    game_view_controller.mm
    honeycomb_options.mm
    honeycomb_store.mm
    import_view.mm
    importer.mm
    look.mm
    look_driver.mm
    main.mm
    main_screen.mm
    menu_pad.mm
    mii_maker.mm
    mii_view.mm
    mini_test.mm
    mirror_mask.mm
    online.mm
    own_keyboard.mm
    pause_menu.h
    pause_menu.mm
    profile_card.mm
    rows_controller.mm
    scouting.mm
    setup.mm
    shared_list.mm
    sounds.mm
    stack_settings.mm
    trigger_settings.mm
)
add_executable(honeybee
    ${SOURCES}
    app_settings.h
    banner_view.h
    cell_settings.h
    cheat_list.h
    color_disc.h
    controller_input.h
    controls_view.h
    diagnostics.h
    dialog.h
    editor_view.h
    font_list.h
    fonts.h
    game_options.h
    game_view_controller.h
    gravity_check.h
    honeycomb_options.h
    honeycomb_store.h
    import_view.h
    importer.h
    look.h
    main_screen.h
    menu_pad.h
    mii_maker.h
    mii_view.h
    mirror_mask.h
    online.h
    own_keyboard.h
    profile_card.h
    rows_controller.h
    scouting.h
    setup.h
    shared_list.h
    sounds.h
    stack_settings.h
    trigger_settings.h
)
set_source_files_properties(${SOURCES} PROPERTIES COMPILE_OPTIONS "-fobjc-arc")
set_target_properties(honeybee PROPERTIES
    OUTPUT_NAME Honeybee
    OBJCXX_STANDARD 20
    OBJCXX_STANDARD_REQUIRED ON
    MACOSX_BUNDLE TRUE
    MACOSX_BUNDLE_INFO_PLIST ${CMAKE_CURRENT_SOURCE_DIR}/Info.plist.in
)
target_link_libraries(honeybee PRIVATE honeybee_session audio_core honeybee_common)
target_link_libraries(honeybee PRIVATE
    "-framework AVFoundation"
    "-framework AudioToolbox"
    "-framework CoreGraphics"
    "-framework CoreText"
    "-framework CoreMotion"
    "-framework Foundation"
    "-framework GameController"
    "-framework IOSurface"
    "-framework Metal"
    "-framework PhotosUI"
    "-framework QuartzCore"
    "-framework UIKit"
    "-framework UniformTypeIdentifiers"
)
add_custom_command(TARGET honeybee POST_BUILD
    COMMAND ${CMAKE_COMMAND} -E copy_directory ${CMAKE_CURRENT_SOURCE_DIR}/icons
            $<TARGET_BUNDLE_CONTENT_DIR:honeybee>
    COMMAND ${CMAKE_COMMAND} -E copy_directory ${CMAKE_CURRENT_SOURCE_DIR}/../honeycombs
            $<TARGET_BUNDLE_CONTENT_DIR:honeybee>
    COMMAND ${CMAKE_COMMAND} -E copy_directory ${CMAKE_CURRENT_SOURCE_DIR}/look
            $<TARGET_BUNDLE_CONTENT_DIR:honeybee>
)
