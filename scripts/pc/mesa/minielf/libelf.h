/*
 * ColorOS x86 (PC): a tiny in-memory libelf, enough for Mesa's NVK cubin parser
 * (src/nouveau/cubin/nv_cubin.c) when building for Android with the NDK, which has no libelf.
 * Only 64-bit ELF images given with elf_memory() are supported, read-only.
 *
 * SPDX-License-Identifier: MIT
 */
#ifndef COLOROS_X86_MINIELF_LIBELF_H
#define COLOROS_X86_MINIELF_LIBELF_H

#include <elf.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef enum {
   ELF_K_NONE = 0,
   ELF_K_AR,
   ELF_K_COFF,
   ELF_K_ELF,
   ELF_K_NUM
} Elf_Kind;

typedef enum {
   ELF_T_BYTE = 0
} Elf_Type;

typedef struct {
   void *d_buf;
   Elf_Type d_type;
   unsigned int d_version;
   size_t d_size;
   int64_t d_off;
   size_t d_align;
} Elf_Data;

typedef struct Elf Elf;
typedef struct Elf_Scn Elf_Scn;

unsigned int elf_version(unsigned int version);
Elf *elf_memory(char *image, size_t size);
Elf_Kind elf_kind(Elf *elf);
int elf_end(Elf *elf);
int elf_errno(void);
const char *elf_errmsg(int error);
int elf_getshdrstrndx(Elf *elf, size_t *dst);
Elf_Scn *elf_getscn(Elf *elf, size_t index);
Elf_Scn *elf_nextscn(Elf *elf, Elf_Scn *scn);
size_t elf_ndxscn(Elf_Scn *scn);
Elf_Data *elf_getdata(Elf_Scn *scn, Elf_Data *data);
char *elf_strptr(Elf *elf, size_t section, size_t offset);
Elf64_Ehdr *elf64_getehdr(Elf *elf);
Elf64_Shdr *elf64_getshdr(Elf_Scn *scn);

#ifdef __cplusplus
}
#endif

#endif
