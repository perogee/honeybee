add_library(honeybee_cli STATIC EXCLUDE_FROM_ALL
    honeybee_cli.h
    honeybee_cli.cpp
    compression_cli.h
    compression_cli.cpp
)

target_link_libraries(honeybee_cli PRIVATE honeybee_common honeybee_core)

if (MSVC)
    target_link_libraries(honeybee_cli PRIVATE getopt)
endif()
