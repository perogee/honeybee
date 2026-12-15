add_executable(honeybee_room_standalone
    honeybee_room_standalone.cpp
)

set_target_properties(honeybee_room_standalone PROPERTIES OUTPUT_NAME "honeybee-room")

if (BSD STREQUAL "NetBSD")
    include(DisablePaxMprotect)
    disable_pax_mprotect(honeybee_room_standalone)
endif()

target_link_libraries(honeybee_room_standalone PRIVATE honeybee_room)

if(UNIX AND NOT APPLE)
    install(TARGETS honeybee_room_standalone RUNTIME DESTINATION "${CMAKE_INSTALL_PREFIX}/bin")
endif()
