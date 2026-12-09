/*
 * cxvmport: call the VMware backdoor (I/O port 0x5658) from user mode and show which registers come
 * back changed. Read-only: GETVERSION and ABSPOINTER_STATUS only (no mouse commands, nothing is
 * changed in the VM). Used to see whether VMware, like QEMU's vmmouse, rewrites registers that the
 * 6.12 kernel's vmware_hypercall1() assumes are preserved (README「電源オフで再起動していた」).
 * Test tool, not in the ISO. VMware allows the backdoor from user mode; QEMU/KVM does not (SIGSEGV).
 *
 *   NDK: x86_64-linux-android35-clang -O2 -Wall -static -o cxvmport cxvmport.c
 *   adb push cxvmport /data/local/tmp/ && adb shell /data/local/tmp/cxvmport
 */
#include <setjmp.h>
#include <signal.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>

static sigjmp_buf jb;
static void onsig(int s) { siglongjmp(jb, s); }
static const char *const names[6] = {"rax", "rbx", "rcx", "rdx", "rsi", "rdi"};

static void call(const char *what, uint64_t ecx_cmd)
{
	uint64_t r[6] = {
		0x564d5868u,			/* rax: VMWARE_HYPERVISOR_MAGIC */
		0xbbbbbbbb00000000ull,		/* rbx: in1 = 0, garbage in the upper half */
		ecx_cmd,			/* rcx: command */
		0xdddddddd00005658ull,		/* rdx: port, garbage in the upper half */
		0x5555555512345678ull,		/* rsi */
		0x7777777787654321ull,		/* rdi */
	};
	uint64_t in[6];

	memcpy(in, r, sizeof(in));
	if (sigsetjmp(jb, 1)) {
		printf("%s: the backdoor is not reachable from user mode\n", what);
		return;
	}
	__asm__ volatile("inl %%dx, %%eax"
			 : "+a"(r[0]), "+b"(r[1]), "+c"(r[2]), "+d"(r[3]), "+S"(r[4]), "+D"(r[5])
			 :
			 : "memory", "cc");
	printf("%s:\n", what);
	for (int i = 0; i < 6; i++)
		printf("  %s %016llx -> %016llx%s\n", names[i], (unsigned long long)in[i],
		       (unsigned long long)r[i], in[i] == r[i] ? "" : "  CHANGED");
}

int main(void)
{
	signal(SIGSEGV, onsig);
	signal(SIGBUS, onsig);
	signal(SIGILL, onsig);
	call("GETVERSION (10)", 10);
	call("ABSPOINTER_STATUS (40)", 40);
	return 0;
}
