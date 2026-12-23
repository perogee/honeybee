set(HONEYBEE_VERSION "0.1.0" CACHE STRING "Version of the app")

set(SOURCES
    cell_settings.mm
    color_disc.mm
    controller_input.mm
    controls_view.mm
    diagnostics.mm
    editor_view.mm
    font_list.mm
    fonts.mm
    game_list_controller.mm
    game_view_controller.mm
    honeycomb_options.mm
    honeycomb_store.mm
    main.mm
    metal_probe.mm
    mii_maker.mm
    mirror_mask.mm
    online.mm
    own_keyboard.mm
    pause_menu.h
    pause_menu.mm
    rows_controller.mm
    shared_list.mm
    stack_settings.mm
    trigger_settings.mm
)
add_executable(honeybee
    ${SOURCES}
    cell_settings.h
    color_disc.h
    controller_input.h
    controls_view.h
    diagnostics.h
    editor_view.h
    font_list.h
    fonts.h
    game_list_controller.h
    game_view_controller.h
    gravity_check.h
    honeycomb_options.h
    honeycomb_store.h
    mii_maker.h
    mirror_mask.h
    online.h
    own_keyboard.h
    rows_controller.h
    shared_list.h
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
    "-framework SceneKit"
    "-framework UIKit"
    "-framework UniformTypeIdentifiers"
)
add_custom_command(TARGET honeybee POST_BUILD
    COMMAND ${CMAKE_COMMAND} -E copy_directory ${CMAKE_CURRENT_SOURCE_DIR}/icons
            $<TARGET_BUNDLE_CONTENT_DIR:honeybee>
    COMMAND ${CMAKE_COMMAND} -E copy_directory ${CMAKE_CURRENT_SOURCE_DIR}/../honeycombs
            $<TARGET_BUNDLE_CONTENT_DIR:honeybee>
)
