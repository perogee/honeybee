set(CMAKE_MODULE_PATH ${CMAKE_MODULE_PATH} ${PROJECT_SOURCE_DIR}/CMakeModules)

add_library(honeybee_room STATIC EXCLUDE_FROM_ALL
    precompiled_headers.h
    honeybee_room.cpp
    honeybee_room.h
    honeybee_room.rc
)

create_target_directory_groups(honeybee_room)

target_link_libraries(honeybee_room PRIVATE honeybee_common network)
if (ENABLE_WEB_SERVICE)
    target_link_libraries(honeybee_room PRIVATE web_service)
endif()

target_link_libraries(honeybee_room PRIVATE cryptopp)
if (MSVC)
    target_link_libraries(honeybee_room PRIVATE getopt)
endif()
target_link_libraries(honeybee_room PRIVATE ${PLATFORM_LIBRARIES} Threads::Threads)

if(UNIX AND NOT APPLE)
    install(TARGETS honeybee_room RUNTIME DESTINATION "${CMAKE_INSTALL_PREFIX}/bin")
endif()

if (HONEYBEE_USE_PRECOMPILED_HEADERS)
    target_precompile_headers(honeybee_room PRIVATE precompiled_headers.h)
endif()

# Bundle in-place on MSVC so dependencies can be resolved by builds.
if (MSVC)
    include(BundleTarget)
    bundle_target_in_place(honeybee_room)
endif()
