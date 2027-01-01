# The iPhone app. On Windows only the part that runs games is built, as a test program.
add_library(honeybee_session STATIC
    archive.cpp
    archive.h
    asset_painter.cpp
    asset_painter.h
    banner.cpp
    banner.h
    cell_input.cpp
    cell_input.h
    editor.cpp
    editor.h
    game_files.cpp
    game_files.h
    game_things.cpp
    game_things.h
    honeycomb.cpp
    honeycomb.h
    mii_figure.cpp
    mii_figure.h
    mii_head.cpp
    mii_head.h
    mii_list.cpp
    mii_list.h
    mii_parts.cpp
    mii_parts.h
    own_mii.cpp
    own_mii.h
    saved_data.cpp
    saved_data.h
    scout.cpp
    scout.h
    session.cpp
    session.h
    value_finder.cpp
    value_finder.h
)
target_include_directories(honeybee_session PUBLIC ${PROJECT_SOURCE_DIR}/src)
target_link_libraries(honeybee_session PRIVATE honeybee_common honeybee_core video_core audio_core network)
target_link_libraries(honeybee_session PRIVATE ${PLATFORM_LIBRARIES} Threads::Threads json-headers lodepng)

if (IOS)
    add_subdirectory(ios)
elseif (WIN32)
    add_executable(honeybee_test test_window.cpp)
    target_link_libraries(honeybee_test PRIVATE honeybee_session)
endif()
