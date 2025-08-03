#include "riiv_patches.h"
#include "string.h"
#include "mem.h"
#include "syscalls.h"
#include "plugin.h"
#include "fat.h"
#include "dip_calls.h"

#define MAX_FOUND 8
#define MIN(a, b) ((a) < (b) ? (a) : (b))
#define DIPIDLE_TIMEOUT 37968750 // 20s in starlet timer units

static u32 allocated_patches[PATCHTYPE_MAX];
static u32 patch_count[PATCHTYPE_MAX];
static void* patches[PATCHTYPE_MAX];

u64 shift_base = 0x200000000ULL;
u32 current_partition = 0;
u32 patch_partition = 0;


struct DIPFile {
    s16 fileid;
    s32 fd;
    u32 lastaccess;
    struct DIPFile *next;
};

static struct DIPFile DIPFiles[MAX_FOUND];

static struct DIPFile* OpenFiles = NULL;
static struct DIPFile* FreeFiles = NULL;

struct temporary_patch
{
	s64 Offset;
	s64 Length;
	s64 FileOffset;
};

int riiv_patches_init() {
    FreeFiles = DIPFiles;
    OpenFiles = NULL;
    int i;
    for (i = 0; i < MAX_FOUND-1; i++) {
        DIPFiles[i].fd = -1;
        DIPFiles[i].next = DIPFiles + i + 1;
    }
    DIPFiles[MAX_FOUND-1].fd = -1;
    DIPFiles[MAX_FOUND-1].next = NULL;


    memset(patches, 0, sizeof(patches));
    memset(patch_count, 0, sizeof(patch_count));
    memset(allocated_patches, 0, sizeof(allocated_patches));

    shift_base = 0x200000000ULL;
    current_partition = 0;

    return 0;
}

int get_patch_size(int patch_index) {
    switch (patch_index) {
        case PATCHTYPE_PATCH:
            return sizeof(struct patch);
        case PATCHTYPE_SHIFT:
            return sizeof(struct shift);
        case PATCHTYPE_FILE:
            return sizeof(struct file_desc);
        
    }
    return 0;
}

bool reallocate(int patch_index, int toadd) {
    if (patch_index >= PATCHTYPE_MAX)
        return false;
    
    int size = get_patch_size(patch_index);
    int allocated = allocated_patches[patch_index] + toadd;
    void* old = patches[patch_index];
    patches[patch_index] = Mem_Alloc(allocated * size);
    if (!patches[patch_index]) {
        patches[patch_index] = old;
        return false;
    } else if (old) {
        memcpy(patches[patch_index], old, size * MIN(patch_count[patch_index], (u32)allocated));
        Mem_Free(old);
    }

    allocated_patches[patch_index] = allocated;
    
    return true;
}

int find_patch(int index, s64 pos, u32 len, void** found, int limit) {
    int size = get_patch_size(index);

    int count = 0;
    u32 i;
    for (i = 0; i < patch_count[index]; i++) {
        void* pointer = (u8*)patches[index] + i * size;
        struct offset_patch* patch = (struct offset_patch*) pointer;
        s64 offset = pos - ((s64)patch->offset << 2);
        if ((offset == 0) || (offset < 0 && offset + len > 0) || (offset > 0 && offset < patch->length)) {
            found[count++] = pointer;
            if (count == limit)
                break;
        }
    }

    return count;
}


// TODO: Implement EMU
// Not strictly necessary, but if not implemented, savegames will overwrite each other
int do_emu(const char* nand_dir, const char* ext_dir, const int* clone) {
    return 0;
}

void cleanup_dip_filelist();

static struct DIPFile* get_file(s16 fileid) {
    struct DIPFile *ThisFile = NULL;
    // free it if we full
    // PROBABLY A BETTER PLACE TO DO THIS??? FIXME
    if (FreeFiles == NULL)
        cleanup_dip_filelist();
    if (OpenFiles == NULL) {
        OpenFiles = ThisFile = FreeFiles;
        FreeFiles = FreeFiles->next;
        ThisFile->next = NULL;
    } else if (OpenFiles->fileid == fileid) {
        ThisFile = OpenFiles;
    } else {
        struct DIPFile* PrevFile = OpenFiles;
        for (ThisFile=OpenFiles->next; ThisFile->next; PrevFile=ThisFile, ThisFile=ThisFile->next) {
            if (ThisFile->fileid == fileid)
                break;
        }
        if (ThisFile->fileid != fileid) {
            if (FreeFiles==NULL) { // close oldest open file and free that thang!!!
                PrevFile->next = ThisFile->next;
                os_close(ThisFile->fd);
                ThisFile->fd = -1;
                ThisFile->next = FreeFiles;
                FreeFiles = ThisFile;
            }

            ThisFile = FreeFiles;
            FreeFiles = FreeFiles->next;
        } else {
            PrevFile->next = ThisFile->next;
        }
        ThisFile->next = OpenFiles;
        OpenFiles = ThisFile;
    }
    return ThisFile;
}

static bool read_file(s16 fileid, u32 offset, void* buffer, u32 length) {
    void* data = buffer;

    struct file_desc* file = (struct file_desc*)patches[PATCHTYPE_FILE] + fileid;
    struct DIPFile *ThisFile = get_file(fileid);
    if (ThisFile == NULL) {
        // WHAT THE SCALLOP
        DI_Printf("GET FILE FAILED! DEAR GOD");
        return false;
    }
    if (ThisFile->fd < 0) {
        // those who dont cluster
        ThisFile->fd = FAT_Open(file->filename, FA_READ);

        if (ThisFile->fd < 0) { // move back to free list
            DI_Printf("FAT_Open failed!");
            OpenFiles = ThisFile->next;
            ThisFile->next = FreeFiles;
            FreeFiles = ThisFile;
            return false;
        }
    }

    // TODO: alignment

    // seek from beginning
    os_seek(ThisFile->fd, offset, 0);

    int ret = os_read(ThisFile->fd, (u8*)data, length);

    ThisFile->lastaccess = os_timer_now();

    os_sync_after_write(buffer, length);

    return ret >= 0;

}

// those who clean...
// in riivolution, this is called every 2 seconds,
// but here that would require patching way way
// too much  :/
// tbf, not STRICTLY necessary, BUT, who wants to work with a full list?
void cleanup_dip_filelist() {
    u32 time_now = os_timer_now();
    struct DIPFile *PrevFile = NULL;
    struct DIPFile *ThisFile = OpenFiles;

    while (ThisFile && (time_now - ThisFile->lastaccess) < DIPIDLE_TIMEOUT) {
        PrevFile = ThisFile;
        ThisFile = ThisFile->next;
    }

    if (PrevFile)
        PrevFile->next = NULL;
    else
        OpenFiles = NULL;
    
    while (ThisFile) {
        PrevFile = ThisFile;
        os_close(ThisFile->fd);
        ThisFile->fd = -1;
        ThisFile = ThisFile->next;
        PrevFile->next = FreeFiles;
        FreeFiles = PrevFile;
    }
}

int try_read_patch(void* _buffer_in, u32 length_in, void* buffer_io, u32 length_io) {
    u32* buffer_in = (u32*) _buffer_in;

    u32 len = buffer_in[1];
    s64 pos = (s64)buffer_in[2] << 2;

    if (patch_partition != current_partition) {
        return DI_HandleLowRead(buffer_in, buffer_io, length_io);
    }

    int i;

    struct shift* shifts[MAX_FOUND];
    int found_shifts = find_patch(PATCHTYPE_SHIFT, pos, len, (void**) shifts, MAX_FOUND);

    STACK_ALIGN(u8, tempmessagebufferin, 0x20, 0x20);
    if (found_shifts) {
        
        length_in = MIN(length_in, 0x20);
        memcpy(tempmessagebufferin, buffer_io, length_io);
        buffer_in = (u32*)tempmessagebufferin;

        for (i = 0; i < found_shifts; i++) {
            struct shift* shift = shifts[i];
            s64 offset = pos - ((s64)shift->offset.offset << 2);
            u32* bufferoffset = (u32*)buffer_in + 2;
            *bufferoffset = (offset + ((u64)shift->original_offset << 2)) >> 2;
        }

        os_sync_after_write(buffer_in, length_in);
    }

    struct patch* found[MAX_FOUND];
    int foundpatches = find_patch(PATCHTYPE_PATCH, pos, len, (void**) found, MAX_FOUND);
    if (foundpatches == 0) {
        return DI_HandleLowRead(buffer_in, (u32*)buffer_io, length_in);
    }

    struct temporary_patch patches[MAX_FOUND];
    bool file_cover = false;
    for (i = 0; i < foundpatches; i++) {
        struct patch* patch = found[i];
        patches[i].Length = patch->offset.length;
        patches[i].Offset = ((s64)patch->offset.offset << 2) - pos;
        patches[i].FileOffset = 0;
        if (patches[i].Offset < 0) {
            patches[i].Length += patches[i].Offset;
            patches[i].FileOffset -= patches[i].Offset;
            patches[i].Offset = 0;
        }
        patches[i].Length = MIN(patches[i].Length, len - patches[i].Offset);

        if (patches[i].Offset == 0 && patches[i].Length == len)
            file_cover = true;
    }
    if (!file_cover) {
        if ((u64) pos < shift_base || found_shifts) {
            DI_HandleLowRead(buffer_in, (u32*)buffer_io, length_in);
        }
        os_sync_before_read(buffer_io, length_io);
    }
    for (i = 0; i < foundpatches; i++) {
        if (!read_file(found[i]->file, patches[i].FileOffset, (u8*)buffer_io + patches[i].Offset, patches[i].Length))
            return 2;
    }

    return 1;
}

int add_patch(int index, void* data) {
    if (patch_count[index] == allocated_patches[index]) {
        if (!reallocate(index, 1))
            return -1;
    }
    int size = get_patch_size(index);
    memcpy((u8*)patches[index] + patch_count[index] * size, data, size);

    return patch_count[index]++;
}