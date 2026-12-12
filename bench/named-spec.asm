BENCH-NAMED-SPEC.bin:     file format binary


Disassembly of section .data:

0000000000000000 <.data>:
   0:	55                   	push   %rbp
   1:	48 89 e5             	mov    %rsp,%rbp
   4:	48 81 ec 70 00 00 00 	sub    $0x70,%rsp
   b:	48 83 f9 02          	cmp    $0x2,%rcx
   f:	0f 85 66 01 00 00    	jne    0x17b
  15:	31 c0                	xor    %eax,%eax
  17:	48 89 bd f8 ff ff ff 	mov    %rdi,-0x8(%rbp)
  1e:	48 89 b5 f0 ff ff ff 	mov    %rsi,-0x10(%rbp)
  25:	48 89 85 e8 ff ff ff 	mov    %rax,-0x18(%rbp)
  2c:	48 89 85 e0 ff ff ff 	mov    %rax,-0x20(%rbp)
  33:	48 89 85 d8 ff ff ff 	mov    %rax,-0x28(%rbp)
  3a:	48 89 85 d0 ff ff ff 	mov    %rax,-0x30(%rbp)
  41:	48 89 85 c8 ff ff ff 	mov    %rax,-0x38(%rbp)
  48:	48 89 85 c0 ff ff ff 	mov    %rax,-0x40(%rbp)
  4f:	48 89 85 b8 ff ff ff 	mov    %rax,-0x48(%rbp)
  56:	48 89 85 b0 ff ff ff 	mov    %rax,-0x50(%rbp)
  5d:	48 89 85 a8 ff ff ff 	mov    %rax,-0x58(%rbp)
  64:	48 89 85 a0 ff ff ff 	mov    %rax,-0x60(%rbp)
  6b:	48 89 85 98 ff ff ff 	mov    %rax,-0x68(%rbp)
  72:	48 c7 c2 00 00 00 00 	mov    $0x0,%rdx
  79:	48 8b 9d f8 ff ff ff 	mov    -0x8(%rbp),%rbx
  80:	48 89 de             	mov    %rbx,%rsi
  83:	48 89 d3             	mov    %rdx,%rbx
  86:	48 8b 95 f0 ff ff ff 	mov    -0x10(%rbp),%rdx
  8d:	48 c7 c7 00 00 00 00 	mov    $0x0,%rdi
  94:	49 83 7f 50 00       	cmpq   $0x0,0x50(%r15)
  99:	0f 85 ea 01 00 00    	jne    0x289
  9f:	48 89 f8             	mov    %rdi,%rax
  a2:	48 09 f0             	or     %rsi,%rax
  a5:	a8 01                	test   $0x1,%al
  a7:	0f 85 b3 01 00 00    	jne    0x260
  ad:	48 39 f7             	cmp    %rsi,%rdi
  b0:	0f 8d d4 00 00 00    	jge    0x18a
  b6:	49 89 d0             	mov    %rdx,%r8
  b9:	49 c7 c1 fe 3f 00 00 	mov    $0x3ffe,%r9
  c0:	48 89 f8             	mov    %rdi,%rax
  c3:	4c 09 c8             	or     %r9,%rax
  c6:	a8 01                	test   $0x1,%al
  c8:	0f 85 5b 01 00 00    	jne    0x229
  ce:	48 89 f8             	mov    %rdi,%rax
  d1:	4c 21 c8             	and    %r9,%rax
  d4:	49 89 c1             	mov    %rax,%r9
  d7:	4c 89 c0             	mov    %r8,%rax
  da:	83 e0 0f             	and    $0xf,%eax
  dd:	83 f8 07             	cmp    $0x7,%eax
  e0:	0f 85 0c 01 00 00    	jne    0x1f2
  e6:	4c 89 c0             	mov    %r8,%rax
  e9:	83 78 f9 03          	cmpl   $0x3,-0x7(%rax)
  ed:	0f 85 ff 00 00 00    	jne    0x1f2
  f3:	4d 89 cb             	mov    %r9,%r11
  f6:	41 f6 c3 01          	test   $0x1,%r11b
  fa:	0f 85 f2 00 00 00    	jne    0x1f2
 100:	4c 3b 58 01          	cmp    0x1(%rax),%r11
 104:	0f 83 e8 00 00 00    	jae    0x1f2
 10a:	4a 8b 44 98 09       	mov    0x9(%rax,%r11,4),%rax
 10f:	49 89 c0             	mov    %rax,%r8
 112:	4c 8b 1d e7 ce ff ff 	mov    -0x3119(%rip),%r11        # 0xffffffffffffd000
 119:	4c 3b 1d e0 0e 00 00 	cmp    0xee0(%rip),%r11        # 0x1000
 120:	0f 85 9c 00 00 00    	jne    0x1c2
 126:	48 89 d8             	mov    %rbx,%rax
 129:	4c 09 c0             	or     %r8,%rax
 12c:	a8 01                	test   $0x1,%al
 12e:	0f 85 8e 00 00 00    	jne    0x1c2
 134:	48 89 d8             	mov    %rbx,%rax
 137:	4c 01 c0             	add    %r8,%rax
 13a:	0f 80 82 00 00 00    	jo     0x1c2
 140:	48 89 c3             	mov    %rax,%rbx
 143:	49 c7 c0 02 00 00 00 	mov    $0x2,%r8
 14a:	48 89 f8             	mov    %rdi,%rax
 14d:	4c 09 c0             	or     %r8,%rax
 150:	a8 01                	test   $0x1,%al
 152:	0f 85 3a 00 00 00    	jne    0x192
 158:	48 89 f8             	mov    %rdi,%rax
 15b:	4c 01 c0             	add    %r8,%rax
 15e:	0f 80 2e 00 00 00    	jo     0x192
 164:	48 89 c7             	mov    %rax,%rdi
 167:	e9 28 ff ff ff       	jmp    0x94
 16c:	48 89 d0             	mov    %rdx,%rax
 16f:	b9 01 00 00 00       	mov    $0x1,%ecx
 174:	f8                   	clc
 175:	48 8d 65 00          	lea    0x0(%rbp),%rsp
 179:	5d                   	pop    %rbp
 17a:	c3                   	ret
 17b:	49 8b 47 18          	mov    0x18(%r15),%rax
 17f:	49 89 47 10          	mov    %rax,0x10(%r15)
 183:	f9                   	stc
 184:	48 8d 65 00          	lea    0x0(%rbp),%rsp
 188:	5d                   	pop    %rbp
 189:	c3                   	ret
 18a:	48 89 da             	mov    %rbx,%rdx
 18d:	e9 da ff ff ff       	jmp    0x16c
 192:	48 89 95 f0 ff ff ff 	mov    %rdx,-0x10(%rbp)
 199:	48 89 9d e0 ff ff ff 	mov    %rbx,-0x20(%rbp)
 1a0:	48 89 b5 d8 ff ff ff 	mov    %rsi,-0x28(%rbp)
 1a7:	48 89 bd d0 ff ff ff 	mov    %rdi,-0x30(%rbp)
 1ae:	4c 89 85 98 ff ff ff 	mov    %r8,-0x68(%rbp)
 1b5:	49 ff 47 68          	incq   0x68(%r15)
 1b9:	4d 8d 5f 68          	lea    0x68(%r15),%r11
 1bd:	e9 16 f0 ff ff       	jmp    0xfffffffffffff1d8
 1c2:	48 89 95 f0 ff ff ff 	mov    %rdx,-0x10(%rbp)
 1c9:	48 89 b5 d8 ff ff ff 	mov    %rsi,-0x28(%rbp)
 1d0:	48 89 bd d0 ff ff ff 	mov    %rdi,-0x30(%rbp)
 1d7:	48 89 9d c8 ff ff ff 	mov    %rbx,-0x38(%rbp)
 1de:	4c 89 85 a8 ff ff ff 	mov    %r8,-0x58(%rbp)
 1e5:	49 ff 47 68          	incq   0x68(%r15)
 1e9:	4d 8d 5f 68          	lea    0x68(%r15),%r11
 1ed:	e9 9d ef ff ff       	jmp    0xfffffffffffff18f
 1f2:	48 89 95 f0 ff ff ff 	mov    %rdx,-0x10(%rbp)
 1f9:	48 89 b5 d8 ff ff ff 	mov    %rsi,-0x28(%rbp)
 200:	48 89 bd d0 ff ff ff 	mov    %rdi,-0x30(%rbp)
 207:	48 89 9d c8 ff ff ff 	mov    %rbx,-0x38(%rbp)
 20e:	4c 89 85 c0 ff ff ff 	mov    %r8,-0x40(%rbp)
 215:	4c 89 8d b0 ff ff ff 	mov    %r9,-0x50(%rbp)
 21c:	49 ff 47 68          	incq   0x68(%r15)
 220:	4d 8d 5f 68          	lea    0x68(%r15),%r11
 224:	e9 21 ef ff ff       	jmp    0xfffffffffffff14a
 229:	48 89 95 f0 ff ff ff 	mov    %rdx,-0x10(%rbp)
 230:	48 89 b5 d8 ff ff ff 	mov    %rsi,-0x28(%rbp)
 237:	48 89 bd d0 ff ff ff 	mov    %rdi,-0x30(%rbp)
 23e:	48 89 9d c8 ff ff ff 	mov    %rbx,-0x38(%rbp)
 245:	4c 89 85 c0 ff ff ff 	mov    %r8,-0x40(%rbp)
 24c:	4c 89 8d b8 ff ff ff 	mov    %r9,-0x48(%rbp)
 253:	49 ff 47 68          	incq   0x68(%r15)
 257:	4d 8d 5f 68          	lea    0x68(%r15),%r11
 25b:	e9 c5 ee ff ff       	jmp    0xfffffffffffff125
 260:	48 89 95 f0 ff ff ff 	mov    %rdx,-0x10(%rbp)
 267:	48 89 9d e0 ff ff ff 	mov    %rbx,-0x20(%rbp)
 26e:	48 89 b5 d8 ff ff ff 	mov    %rsi,-0x28(%rbp)
 275:	48 89 bd d0 ff ff ff 	mov    %rdi,-0x30(%rbp)
 27c:	49 ff 47 68          	incq   0x68(%r15)
 280:	4d 8d 5f 68          	lea    0x68(%r15),%r11
 284:	e9 4b ee ff ff       	jmp    0xfffffffffffff0d4
 289:	48 89 95 f0 ff ff ff 	mov    %rdx,-0x10(%rbp)
 290:	48 89 9d e0 ff ff ff 	mov    %rbx,-0x20(%rbp)
 297:	48 89 b5 d8 ff ff ff 	mov    %rsi,-0x28(%rbp)
 29e:	48 89 bd d0 ff ff ff 	mov    %rdi,-0x30(%rbp)
 2a5:	49 ff 47 68          	incq   0x68(%r15)
 2a9:	4d 8d 5f 68          	lea    0x68(%r15),%r11
 2ad:	e9 fe ed ff ff       	jmp    0xfffffffffffff0b0
