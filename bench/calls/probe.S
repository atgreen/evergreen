// SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
// SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

// Independently assemble the EGC1 records and text for one pinned body.
#include "abi.h"
.section .fixups,"a"
fixups:
.section .maps,"a"
maps:
.section .resumes,"a"
resumes:
.text
start:
.macro resume id,phase=0
.Lop\@:
.pushsection .resumes
.long \id, \phase, .Lop\@-start
.popsection
.endm

.macro patch kind,target
.Lpatch\@:
.long 0
.pushsection .fixups
.long .Lpatch\@-start, \kind, \target
.popsection
.endm

.macro branch cond,target
.if \cond
.byte 0x0f,\cond
.else
.byte 0xe9
.endif
patch 0,\target-start
.endm

.macro invoke id,slot
{disp32} mov -8(%rbp),%rdi
mov $1,%ecx
.byte 0x48,0x8b,0x05  // mov slot(%rip),%rax
patch 1,\slot
call *(EGCL_ENTRY_OFFSET-EGCL_CALLABLE_TAG)(%rax)
.Lafter\@:
.pushsection .maps
.long .Lafter\@-start
.popsection
branch 0x82,transfer
{disp32} mov %rax,-8(%rbp)
resume \id,1
.endm

.macro leave_frame
lea 0(%rbp),%rsp
pop %rbp
ret
.endm

push %rbp
mov %rsp,%rbp
.byte 0x48,0x81,0xec
.long FRAME
cmp $ARITY,%rcx
branch 0x85,arity
{disp32} mov %rdi,-8(%rbp)
#ifdef LOOP
{disp32} mov %rsi,-16(%rbp)
#ifdef PRESSURE
{disp32} mov %rdx,-24(%rbp)
{disp32} mov %r8,-32(%rbp)
{disp32} mov %r9,-40(%rbp)
{disp32} mov %r10,-48(%rbp)
#endif
resume 1
head:
resume 2
{disp32} mov -8(%rbp),%rax
{disp32} mov -16(%rbp),%rdx
mov %eax,%ecx
or %edx,%ecx
test $EGCL_FIXNUM_MASK,%cl
branch 0x85,number
cmp %rdx,%rax
branch 0x8d,done
resume 3
invoke 3,0
resume 4
branch 0,head
resume 5
done:
resume 6
#ifdef PRESSURE
.byte 0x49,0x81,0x7f,EGCL_EXEC_CAPACITY
.long 2
branch 0x83,ready
mov $2,%esi
mov %r15,%rdi
call *EGCL_EXEC_PREPARE(%r15)
test %eax,%eax
branch 0x85,exhausted
ready:
mov (%r15),%r11
{disp32} mov -40(%rbp),%rax
{disp32} mov %rax,0(%r11)
{disp32} mov -48(%rbp),%rax
{disp32} mov %rax,8(%r11)
#endif
#elif defined(LINK)
resume 1
invoke 1,1
resume 2
#else
xor %eax,%eax
{disp32} mov %rax,-16(%rbp)
resume 1
movabs $2,%rax
{disp32} mov %rax,-16(%rbp)
resume 2
{disp32} mov -8(%rbp),%rax
{disp32} mov -16(%rbp),%rdx
test $EGCL_FIXNUM_MASK,%al
branch 0x85,slow
test $EGCL_FIXNUM_MASK,%dl
branch 0x85,slow
add %rdx,%rax
branch 0x80,slow
{disp32} mov %rax,-8(%rbp)
resume 3
#if COUNT == 8
.byte 0x49,0x81,0x7f,EGCL_EXEC_CAPACITY
.long 5
branch 0x83,ready
mov $5,%esi
mov %r15,%rdi
call *EGCL_EXEC_PREPARE(%r15)
test %eax,%eax
branch 0x85,exhausted
ready:
mov (%r15),%r11
.irp offset,0,8,16,24,32
{disp32} mov -16(%rbp),%rax
{disp32} mov %rax,\offset(%r11)
.endr
#endif
#endif
{disp32} mov -8(%rbp),%rax
#if COUNT == 8
{disp32} mov -16(%rbp),%rdx
{disp32} mov -16(%rbp),%r8
#endif
#ifdef PRESSURE
{disp32} mov -24(%rbp),%rdx
{disp32} mov -32(%rbp),%r8
#endif
mov $COUNT,%ecx
clc
leave_frame
#ifdef STEP
resume 4
slow:
resume 5
branch 0,number
#endif
#ifndef LINK
number:
mov EGCL_EXEC_NUMBER_ERROR(%r15),%rax
mov %rax,EGCL_EXEC_PENDING(%r15)
branch 0,transfer
#endif
#if COUNT > 3
exhausted:
mov EGCL_EXEC_STORAGE_ERROR(%r15),%rax
mov %rax,EGCL_EXEC_PENDING(%r15)
branch 0,transfer
#endif
arity:
mov EGCL_EXEC_ARITY_ERROR(%r15),%rax
mov %rax,EGCL_EXEC_PENDING(%r15)
transfer:
stc
leave_frame
end:
.section .fixups
fixend:
.section .maps
mapend:
.section .resumes
resumeend:
.section .header,"a"
.long EGCL_OBJECT_MAGIC,EGCL_LINUX_X64,EGCL_ABI_VERSION,EGCL_TAG_VERSION
.long EGCL_CALL_VERSION,EGCL_MAP_VERSION,EGCL_PRIMITIVE_VERSION
.long ID,1,FRAME,HOMES,end-start,(fixend-fixups)/12,(mapend-maps)/4,(resumeend-resumes)/12
