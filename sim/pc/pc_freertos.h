// SquachWatch-PC -- the few FreeRTOS primitives the real detection engine
// uses, implemented with the C++ standard library. All firmware code runs on
// one UI thread; the radio bridge queues observations and delivers them on
// that thread, so a recursive mutex is all the locking the engine needs.
#pragma once
#include <cstdint>
#include <cstddef>
#include <mutex>

#define portMAX_DELAY 0xFFFFFFFFu
#define pdTRUE  1
#define pdFALSE 0
#define pdPASS  pdTRUE
#define pdMS_TO_TICKS(ms) (ms)
#define portTICK_PERIOD_MS 1
#define portNUM_PROCESSORS 4

using BaseType_t = int;
using UBaseType_t = unsigned int;
using SemaphoreHandle_t = std::recursive_mutex*;
using TaskHandle_t = void*;
using QueueHandle_t = void*;
using TaskFunction_t = void (*)(void*);

inline SemaphoreHandle_t xSemaphoreCreateRecursiveMutex() { return new std::recursive_mutex(); }
inline SemaphoreHandle_t xSemaphoreCreateMutex() { return new std::recursive_mutex(); }
inline BaseType_t xSemaphoreTakeRecursive(SemaphoreHandle_t m, uint32_t) { if (m) m->lock(); return pdTRUE; }
inline BaseType_t xSemaphoreGiveRecursive(SemaphoreHandle_t m) { if (m) m->unlock(); return pdTRUE; }
inline BaseType_t xSemaphoreTake(SemaphoreHandle_t m, uint32_t) { if (m) m->lock(); return pdTRUE; }
inline BaseType_t xSemaphoreGive(SemaphoreHandle_t m) { if (m) m->unlock(); return pdTRUE; }
inline void vTaskDelay(uint32_t) {}
inline void vTaskDelete(TaskHandle_t) {}
inline BaseType_t xTaskCreatePinnedToCore(TaskFunction_t fn, const char*, uint32_t,
                                          void* param, UBaseType_t, TaskHandle_t* handle,
                                          BaseType_t) {
    if (handle) *handle = nullptr;
    if (fn) fn(param);
    return pdTRUE;
}

// Critical sections are defined by radio_inc/esp_wifi.h (the engine includes
// that header), matching the single-threaded PC build.
