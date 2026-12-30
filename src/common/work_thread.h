// Copyright 2026 perogee
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#pragma once

#include <functional>
#include <memory>
#include <utility>
#ifdef __APPLE__
#include <pthread.h>
#else
#include <thread>
#endif

namespace Common {

/// Runs something on a thread of its own that has as much stack as the main one (on Apple's
/// systems, others only get 512 KiB), and gives way to what the user sees.
class WorkThread {
public:
    WorkThread() = default;
    explicit WorkThread(std::function<void()> work) {
#ifdef __APPLE__
        pthread_attr_t attributes;
        pthread_attr_init(&attributes);
        pthread_attr_setstacksize(&attributes, 8 * 1024 * 1024);
        pthread_attr_set_qos_class_np(&attributes, QOS_CLASS_USER_INITIATED, 0);
        auto* const data = new std::function<void()>{std::move(work)};
        const auto run = [](void* given) -> void* {
            const std::unique_ptr<std::function<void()>> owned{
                static_cast<std::function<void()>*>(given)};
            (*owned)();
            return nullptr;
        };
        is_there = pthread_create(&thread, &attributes, run, data) == 0;
        if (!is_there) {
            delete data;
        }
        pthread_attr_destroy(&attributes);
#else
        thread = std::thread{std::move(work)};
        is_there = true;
#endif
    }
    WorkThread(const WorkThread&) = delete;
    WorkThread& operator=(const WorkThread&) = delete;
    WorkThread(WorkThread&& other) noexcept
        : thread{std::exchange(other.thread, {})}, is_there{std::exchange(other.is_there, false)} {}
    /// Only when the one before was joined or detached
    WorkThread& operator=(WorkThread&& other) noexcept {
        thread = std::exchange(other.thread, {});
        is_there = std::exchange(other.is_there, false);
        return *this;
    }

    explicit operator bool() const {
        return is_there;
    }

    void Join() {
        if (std::exchange(is_there, false)) {
#ifdef __APPLE__
            pthread_join(thread, nullptr);
#else
            thread.join();
#endif
        }
    }

    void Detach() {
        if (std::exchange(is_there, false)) {
#ifdef __APPLE__
            pthread_detach(thread);
#else
            thread.detach();
#endif
        }
    }

private:
#ifdef __APPLE__
    pthread_t thread{};
#else
    std::thread thread;
#endif
    bool is_there = false;
};

} // namespace Common
