#ifndef _RIIV_PATCHES_H_
#define _RIIV_PATCHES_H

#include "types.h"


u32 current_partition;
u32 patch_partition;
s32 rvl_device;
u64 shift_base;
bool cluster_hack;

typedef enum e_patchtype {
    PATCHTYPE_PATCH = 0,
    PATCHTYPE_SHIFT,
    PATCHTYPE_FILE,
    PATCHTYPE_MAX
} patchtype;

int riiv_patches_init();


struct offset_patch {
    u32 offset;
    u32 length;
};

struct patch {
    struct offset_patch offset;
    u16 file;
};

struct shift {
    struct offset_patch offset;
    u32 original_offset;
};

struct file_desc {
    union {
        u32 cluster;
        char* filename;
    };
};


int find_patch(int index, s64 pos, u32 len, void** found, int limit);


int try_read_patch(void* buffer_in, u32 length_in, void* buffer_io, u32 length_io);

int do_emu(const char* nand_dir, const char* ext_dir, const int* clone);

int add_patch(int index, void* data);

#endif