//! Export the Temporal C ABI for hosts with or without a Rust runtime.
#![no_std]

extern crate temporal_capi;

use core::alloc::{GlobalAlloc, Layout};
use core::panic::PanicInfo;

extern "C" {
    fn abort() -> !;
    #[cfg(unix)]
    fn posix_memalign(out: *mut *mut u8, alignment: usize, size: usize) -> i32;
    #[cfg(unix)]
    fn free(ptr: *mut u8);
    #[cfg(windows)]
    fn _aligned_malloc(size: usize, alignment: usize) -> *mut u8;
    #[cfg(windows)]
    fn _aligned_free(ptr: *mut u8);
}

// Panics cannot unwind across the C ABI.
#[panic_handler]
fn panic(_: &PanicInfo) -> ! {
    unsafe { abort() }
}

struct System;

#[global_allocator]
static ALLOC: System = System;

// SAFETY: each platform pairs its aligned allocator with the matching free.
// POSIX requires a power-of-two alignment at least as large as a pointer.
unsafe impl GlobalAlloc for System {
    unsafe fn alloc(&self, layout: Layout) -> *mut u8 {
        #[cfg(unix)]
        {
            let mut ptr = core::ptr::null_mut();
            if posix_memalign(
                &mut ptr,
                layout.align().max(core::mem::size_of::<usize>()),
                layout.size(),
            ) != 0
            {
                return core::ptr::null_mut();
            }
            ptr
        }
        #[cfg(windows)]
        _aligned_malloc(layout.size(), layout.align())
    }

    unsafe fn dealloc(&self, ptr: *mut u8, _: Layout) {
        #[cfg(unix)]
        free(ptr);
        #[cfg(windows)]
        _aligned_free(ptr);
    }
}
