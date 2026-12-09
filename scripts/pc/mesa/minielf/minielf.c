/*
 * ColorOS x86 (PC): a tiny in-memory libelf for Mesa's NVK cubin parser on Android (see libelf.h).
 *
 * SPDX-License-Identifier: MIT
 */
#include "libelf.h"

#include <stdlib.h>
#include <string.h>

struct Elf_Scn {
   Elf *elf;
   size_t index;
   Elf64_Shdr *shdr;
   Elf_Data data;
};

struct Elf {
   char *image;
   size_t size;
   Elf_Kind kind;
   Elf64_Ehdr *ehdr;
   size_t nsections;
   struct Elf_Scn *sections;
};

static __thread int last_error;

enum {
   E_NONE = 0,
   E_VERSION,
   E_NOMEM,
   E_FORMAT,
   E_RANGE,
};

static const char *const messages[] = {
   [E_NONE] = "no error",
   [E_VERSION] = "unknown ELF version",
   [E_NOMEM] = "out of memory",
   [E_FORMAT] = "invalid or unsupported ELF image (only 64-bit images are supported)",
   [E_RANGE] = "index or offset out of range",
};

static void *
fail(int error)
{
   last_error = error;
   return NULL;
}

unsigned int
elf_version(unsigned int version)
{
   if (version == EV_NONE)
      return EV_CURRENT;
   if (version != EV_CURRENT) {
      last_error = E_VERSION;
      return EV_NONE;
   }
   return EV_CURRENT;
}

Elf *
elf_memory(char *image, size_t size)
{
   Elf *elf = calloc(1, sizeof(*elf));
   if (!elf)
      return fail(E_NOMEM);
   elf->image = image;
   elf->size = size;
   elf->kind = ELF_K_NONE;

   if (!image || size < sizeof(Elf64_Ehdr) || memcmp(image, ELFMAG, SELFMAG) != 0)
      return elf; /* not ELF: elf_kind() reports ELF_K_NONE */

   Elf64_Ehdr *ehdr = (Elf64_Ehdr *)image;
   if (ehdr->e_ident[EI_CLASS] != ELFCLASS64 || ehdr->e_ident[EI_DATA] != ELFDATA2LSB ||
       ehdr->e_shentsize != sizeof(Elf64_Shdr) || ehdr->e_shoff > size) {
      last_error = E_FORMAT;
      return elf;
   }

   size_t nsections = ehdr->e_shnum;
   if (nsections == 0 && ehdr->e_shoff != 0 && ehdr->e_shoff + sizeof(Elf64_Shdr) <= size)
      nsections = ((Elf64_Shdr *)(image + ehdr->e_shoff))->sh_size; /* extended numbering */
   if (ehdr->e_shoff + nsections * sizeof(Elf64_Shdr) > size) {
      last_error = E_FORMAT;
      return elf;
   }

   elf->sections = calloc(nsections ? nsections : 1, sizeof(struct Elf_Scn));
   if (!elf->sections) {
      free(elf);
      return fail(E_NOMEM);
   }
   for (size_t i = 0; i < nsections; i++) {
      struct Elf_Scn *scn = &elf->sections[i];
      scn->elf = elf;
      scn->index = i;
      scn->shdr = (Elf64_Shdr *)(image + ehdr->e_shoff) + i;
   }
   elf->nsections = nsections;
   elf->ehdr = ehdr;
   elf->kind = ELF_K_ELF;
   return elf;
}

Elf_Kind
elf_kind(Elf *elf)
{
   return elf ? elf->kind : ELF_K_NONE;
}

int
elf_end(Elf *elf)
{
   if (elf) {
      free(elf->sections);
      free(elf);
   }
   return 0;
}

int
elf_errno(void)
{
   int e = last_error;
   last_error = E_NONE;
   return e;
}

const char *
elf_errmsg(int error)
{
   if (error == -1)
      error = last_error;
   if (error < 0 || error >= (int)(sizeof(messages) / sizeof(messages[0])))
      return "unknown error";
   return messages[error];
}

int
elf_getshdrstrndx(Elf *elf, size_t *dst)
{
   if (!elf || elf->kind != ELF_K_ELF) {
      last_error = E_FORMAT;
      return -1;
   }
   size_t index = elf->ehdr->e_shstrndx;
   if (index == SHN_XINDEX && elf->nsections > 0)
      index = elf->sections[0].shdr->sh_link;
   *dst = index;
   return 0;
}

Elf_Scn *
elf_getscn(Elf *elf, size_t index)
{
   if (!elf || elf->kind != ELF_K_ELF || index >= elf->nsections)
      return fail(E_RANGE);
   return &elf->sections[index];
}

Elf_Scn *
elf_nextscn(Elf *elf, Elf_Scn *scn)
{
   if (!elf || elf->kind != ELF_K_ELF)
      return NULL;
   size_t next = scn ? scn->index + 1 : 1; /* like libelf, start after the null section */
   return next < elf->nsections ? &elf->sections[next] : NULL;
}

size_t
elf_ndxscn(Elf_Scn *scn)
{
   return scn ? scn->index : SHN_UNDEF;
}

Elf_Data *
elf_getdata(Elf_Scn *scn, Elf_Data *data)
{
   if (!scn || data) /* one data block per section */
      return NULL;
   Elf64_Shdr *shdr = scn->shdr;
   Elf *elf = scn->elf;
   if (shdr->sh_type != SHT_NOBITS && shdr->sh_offset + shdr->sh_size > elf->size)
      return fail(E_RANGE);
   scn->data.d_buf = shdr->sh_type == SHT_NOBITS ? NULL : elf->image + shdr->sh_offset;
   scn->data.d_type = ELF_T_BYTE;
   scn->data.d_version = EV_CURRENT;
   scn->data.d_size = shdr->sh_size;
   scn->data.d_off = 0;
   scn->data.d_align = shdr->sh_addralign;
   return &scn->data;
}

char *
elf_strptr(Elf *elf, size_t section, size_t offset)
{
   if (!elf || elf->kind != ELF_K_ELF || section >= elf->nsections)
      return fail(E_RANGE);
   Elf64_Shdr *shdr = elf->sections[section].shdr;
   if (shdr->sh_type != SHT_STRTAB || offset >= shdr->sh_size ||
       shdr->sh_offset + shdr->sh_size > elf->size)
      return fail(E_RANGE);
   char *s = elf->image + shdr->sh_offset + offset;
   if (!memchr(s, 0, shdr->sh_size - offset))
      return fail(E_RANGE);
   return s;
}

Elf64_Ehdr *
elf64_getehdr(Elf *elf)
{
   return elf && elf->kind == ELF_K_ELF ? elf->ehdr : fail(E_FORMAT);
}

Elf64_Shdr *
elf64_getshdr(Elf_Scn *scn)
{
   return scn ? scn->shdr : NULL;
}
