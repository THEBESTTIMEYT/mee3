#include <stdint.h>
#include <stdbool.h>
#include <stddef.h>
#include <pthread.h>

/*
 * compat.c — ARMv7 (iOS 9.3.5) runtime compatibility shims for Swift 5.1.5
 *
 * Swift 5.1.5 linked against iPhoneOS13.5.sdk emits references to:
 *   1. __isPlatformVersionAtLeast (availability checks)
 *   2. 32-bit and 64-bit GCC/Clang atomic intrinsics (__atomic_*_4 / _8)
 *   3. ___atomic_is_lock_free
 *
 * On 32-bit ARMv7, 64-bit atomic helper routines are missing from the legacy
 * iOS 9 libSystem/compiler-rt stubs. We provide thread-safe pthread-guarded
 * fallbacks for 64-bit ops and builtin ARMv7 ldrex/strex ops for 32-bit ops.
 */

static pthread_mutex_t g_atomic_mutex_64 = PTHREAD_MUTEX_INITIALIZER;

/* Darwin availability check: always report <= iOS 9.3.5 */
int32_t __isPlatformVersionAtLeast(uint32_t platform, uint32_t major, uint32_t minor, uint32_t subminor) {
    (void)platform;
    /* Target device is iOS 9.3.5 */
    const uint32_t host_major = 9;
    const uint32_t host_minor = 3;
    const uint32_t host_subminor = 5;

    if (host_major != major) {
        return (host_major > major) ? 1 : 0;
    }
    if (host_minor != minor) {
        return (host_minor > minor) ? 1 : 0;
    }
    return (host_subminor >= subminor) ? 1 : 0;
}

/* Lock-free capability query */
bool __atomic_is_lock_free(size_t size, const volatile void *ptr) {
    (void)ptr;
    if (size == 1 || size == 2 || size == 4) {
        return true;
    }
    return false;
}

/* Underscore-prefixed alias referenced by older Swift/LLVM ARMv7 objects */
bool ___atomic_is_lock_free(size_t size, const volatile void *ptr) {
    return __atomic_is_lock_free(size, ptr);
}

/* ---- 32-bit atomics ---- */
uint32_t __atomic_fetch_add_4(volatile void *ptr, uint32_t val, int memorder) {
    (void)memorder;
    return __sync_fetch_and_add((volatile uint32_t *)ptr, val);
}

uint32_t __atomic_fetch_sub_4(volatile void *ptr, uint32_t val, int memorder) {
    (void)memorder;
    return __sync_fetch_and_sub((volatile uint32_t *)ptr, val);
}

uint32_t __atomic_load_4(const volatile void *ptr, int memorder) {
    (void)memorder;
    __sync_synchronize();
    uint32_t v = *(const volatile uint32_t *)ptr;
    __sync_synchronize();
    return v;
}

void __atomic_store_4(volatile void *ptr, uint32_t val, int memorder) {
    (void)memorder;
    __sync_synchronize();
    *(volatile uint32_t *)ptr = val;
    __sync_synchronize();
}

uint32_t __atomic_exchange_4(volatile void *ptr, uint32_t val, int memorder) {
    (void)memorder;
    return __sync_lock_test_and_set((volatile uint32_t *)ptr, val);
}

bool __atomic_compare_exchange_4(
    volatile void *ptr,
    void *expected,
    uint32_t desired,
    bool weak,
    int success_memorder,
    int failure_memorder
) {
    (void)weak;
    (void)success_memorder;
    (void)failure_memorder;
    uint32_t exp = *(uint32_t *)expected;
    uint32_t prev = __sync_val_compare_and_swap((volatile uint32_t *)ptr, exp, desired);
    if (prev == exp) {
        return true;
    }
    *(uint32_t *)expected = prev;
    return false;
}

/* ---- 64-bit atomics (mutex-guarded for strict ARMv7 reliability) ---- */
uint64_t __atomic_fetch_add_8(volatile void *ptr, uint64_t val, int memorder) {
    (void)memorder;
    pthread_mutex_lock(&g_atomic_mutex_64);
    uint64_t old = *(volatile uint64_t *)ptr;
    *(volatile uint64_t *)ptr = old + val;
    pthread_mutex_unlock(&g_atomic_mutex_64);
    return old;
}

uint64_t __atomic_fetch_sub_8(volatile void *ptr, uint64_t val, int memorder) {
    (void)memorder;
    pthread_mutex_lock(&g_atomic_mutex_64);
    uint64_t old = *(volatile uint64_t *)ptr;
    *(volatile uint64_t *)ptr = old - val;
    pthread_mutex_unlock(&g_atomic_mutex_64);
    return old;
}

uint64_t __atomic_load_8(const volatile void *ptr, int memorder) {
    (void)memorder;
    pthread_mutex_lock(&g_atomic_mutex_64);
    uint64_t val = *(const volatile uint64_t *)ptr;
    pthread_mutex_unlock(&g_atomic_mutex_64);
    return val;
}

void __atomic_store_8(volatile void *ptr, uint64_t val, int memorder) {
    (void)memorder;
    pthread_mutex_lock(&g_atomic_mutex_64);
    *(volatile uint64_t *)ptr = val;
    pthread_mutex_unlock(&g_atomic_mutex_64);
}

uint64_t __atomic_exchange_8(volatile void *ptr, uint64_t val, int memorder) {
    (void)memorder;
    pthread_mutex_lock(&g_atomic_mutex_64);
    uint64_t old = *(volatile uint64_t *)ptr;
    *(volatile uint64_t *)ptr = val;
    pthread_mutex_unlock(&g_atomic_mutex_64);
    return old;
}

bool __atomic_compare_exchange_8(
    volatile void *ptr,
    void *expected,
    uint64_t desired,
    bool weak,
    int success_memorder,
    int failure_memorder
) {
    (void)weak;
    (void)success_memorder;
    (void)failure_memorder;
    pthread_mutex_lock(&g_atomic_mutex_64);
    uint64_t exp = *(uint64_t *)expected;
    uint64_t current = *(volatile uint64_t *)ptr;
    bool ok = false;
    if (current == exp) {
        *(volatile uint64_t *)ptr = desired;
        ok = true;
    } else {
        *(uint64_t *)expected = current;
    }
    pthread_mutex_unlock(&g_atomic_mutex_64);
    return ok;
}

uint32_t __atomic_fetch_or_4(volatile void *ptr, uint32_t val, int memorder) {
    (void)memorder;
    return __sync_fetch_and_or((volatile uint32_t *)ptr, val);
}

uint32_t __atomic_fetch_and_4(volatile void *ptr, uint32_t val, int memorder) {
    (void)memorder;
    return __sync_fetch_and_and((volatile uint32_t *)ptr, val);
}

uint32_t __atomic_fetch_xor_4(volatile void *ptr, uint32_t val, int memorder) {
    (void)memorder;
    return __sync_fetch_and_xor((volatile uint32_t *)ptr, val);
}

uint64_t __atomic_fetch_or_8(volatile void *ptr, uint64_t val, int memorder) {
    (void)memorder;
    pthread_mutex_lock(&g_atomic_mutex_64);
    uint64_t old = *(volatile uint64_t *)ptr;
    *(volatile uint64_t *)ptr = old | val;
    pthread_mutex_unlock(&g_atomic_mutex_64);
    return old;
}

uint64_t __atomic_fetch_and_8(volatile void *ptr, uint64_t val, int memorder) {
    (void)memorder;
    pthread_mutex_lock(&g_atomic_mutex_64);
    uint64_t old = *(volatile uint64_t *)ptr;
    *(volatile uint64_t *)ptr = old & val;
    pthread_mutex_unlock(&g_atomic_mutex_64);
    return old;
}

uint64_t __atomic_fetch_xor_8(volatile void *ptr, uint64_t val, int memorder) {
    (void)memorder;
    pthread_mutex_lock(&g_atomic_mutex_64);
    uint64_t old = *(volatile uint64_t *)ptr;
    *(volatile uint64_t *)ptr = old ^ val;
    pthread_mutex_unlock(&g_atomic_mutex_64);
    return old;
}
