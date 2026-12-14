BENCH-ARITHMETIC-SPEC.bin:     file format binary


Disassembly of section .data:

0000000000000000 <.data>:
   0:	55                   	push   %rbp
   1:	48 89 e5             	mov    %rsp,%rbp
   4:	48 81 ec 70 00 00 00 	sub    $0x70,%rsp
   b:	48 83 f9 03          	cmp    $0x3,%rcx
   f:	0f 85 52 01 00 00    	jne    0x167
  15:	31 c0                	xor    %eax,%eax
  17:	48 89 bd f8 ff ff ff 	mov    %rdi,-0x8(%rbp)
  1e:	48 89 b5 f0 ff ff ff 	mov    %rsi,-0x10(%rbp)
  25:	48 89 95 e8 ff ff ff 	mov    %rdx,-0x18(%rbp)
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
  72:	48 8b 95 e8 ff ff ff 	mov    -0x18(%rbp),%rdx
  79:	48 8b 9d f8 ff ff ff 	mov    -0x8(%rbp),%rbx
  80:	48 89 de             	mov    %rbx,%rsi
  83:	48 89 d3             	mov    %rdx,%rbx
  86:	48 8b 95 f0 ff ff ff 	mov    -0x10(%rbp),%rdx
  8d:	48 c7 c7 00 00 00 00 	mov    $0x0,%rdi
  94:	49 83 7f 50 00       	cmpq   $0x0,0x50(%r15)
  99:	0f 85 d6 01 00 00    	jne    0x275
  9f:	48 89 f8             	mov    %rdi,%rax
  a2:	48 09 f0             	or     %rsi,%rax
  a5:	a8 01                	test   $0x1,%al
  a7:	0f 85 9f 01 00 00    	jne    0x24c
  ad:	48 39 f7             	cmp    %rsi,%rdi
  b0:	0f 8d c0 00 00 00    	jge    0x176
  b6:	49 89 d0             	mov    %rdx,%r8
  b9:	49 c7 c1 fe 3f 00 00 	mov    $0x3ffe,%r9
  c0:	48 89 f8             	mov    %rdi,%rax
  c3:	4c 09 c8             	or     %r9,%rax
  c6:	a8 01                	test   $0x1,%al
  c8:	0f 85 47 01 00 00    	jne    0x215
  ce:	48 89 f8             	mov    %rdi,%rax
  d1:	4c 21 c8             	and    %r9,%rax
  d4:	49 89 c1             	mov    %rax,%r9
  d7:	4c 89 c0             	mov    %r8,%rax
  da:	83 e0 0f             	and    $0xf,%eax
  dd:	83 f8 07             	cmp    $0x7,%eax
  e0:	0f 85 f8 00 00 00    	jne    0x1de
  e6:	4c 89 c0             	mov    %r8,%rax
  e9:	83 78 f9 03          	cmpl   $0x3,-0x7(%rax)
  ed:	0f 85 eb 00 00 00    	jne    0x1de
  f3:	4d 89 cb             	mov    %r9,%r11
  f6:	41 f6 c3 01          	test   $0x1,%r11b
  fa:	0f 85 de 00 00 00    	jne    0x1de
 100:	4c 3b 58 01          	cmp    0x1(%rax),%r11
 104:	0f 83 d4 00 00 00    	jae    0x1de
 10a:	4a 8b 44 98 09       	mov    0x9(%rax,%r11,4),%rax
 10f:	49 89 c0             	mov    %rax,%r8
 112:	48 89 d8             	mov    %rbx,%rax
 115:	4c 09 c0             	or     %r8,%rax
 118:	a8 01                	test   $0x1,%al
 11a:	0f 85 8e 00 00 00    	jne    0x1ae
 120:	48 89 d8             	mov    %rbx,%rax
 123:	4c 01 c0             	add    %r8,%rax
 126:	0f 80 82 00 00 00    	jo     0x1ae
 12c:	48 89 c3             	mov    %rax,%rbx
 12f:	49 c7 c0 02 00 00 00 	mov    $0x2,%r8
 136:	48 89 f8             	mov    %rdi,%rax
 139:	4c 09 c0             	or     %r8,%rax
 13c:	a8 01                	test   $0x1,%al
 13e:	0f 85 3a 00 00 00    	jne    0x17e
 144:	48 89 f8             	mov    %rdi,%rax
 147:	4c 01 c0             	add    %r8,%rax
 14a:	0f 80 2e 00 00 00    	jo     0x17e
 150:	48 89 c7             	mov    %rax,%rdi
 153:	e9 3c ff ff ff       	jmp    0x94
 158:	48 89 d0             	mov    %rdx,%rax
 15b:	b9 01 00 00 00       	mov    $0x1,%ecx
 160:	f8                   	clc
 161:	48 8d 65 00          	lea    0x0(%rbp),%rsp
 165:	5d                   	pop    %rbp
 166:	c3                   	ret
 167:	49 8b 47 18          	mov    0x18(%r15),%rax
 16b:	49 89 47 10          	mov    %rax,0x10(%r15)
 16f:	f9                   	stc
 170:	48 8d 65 00          	lea    0x0(%rbp),%rsp
 174:	5d                   	pop    %rbp
 175:	c3                   	ret
 176:	48 89 da             	mov    %rbx,%rdx
 179:	e9 da ff ff ff       	jmp    0x158
 17e:	48 89 95 f0 ff ff ff 	mov    %rdx,-0x10(%rbp)
 185:	48 89 9d e0 ff ff ff 	mov    %rbx,-0x20(%rbp)
 18c:	48 89 b5 d8 ff ff ff 	mov    %rsi,-0x28(%rbp)
 193:	48 89 bd d0 ff ff ff 	mov    %rdi,-0x30(%rbp)
 19a:	4c 89 85 98 ff ff ff 	mov    %r8,-0x68(%rbp)
 1a1:	49 ff 47 68          	incq   0x68(%r15)
 1a5:	4d 8d 5f 68          	lea    0x68(%r15),%r11
 1a9:	e9 3d f0 ff ff       	jmp    0xfffffffffffff1eb
 1ae:	48 89 95 f0 ff ff ff 	mov    %rdx,-0x10(%rbp)
 1b5:	48 89 b5 d8 ff ff ff 	mov    %rsi,-0x28(%rbp)
 1bc:	48 89 bd d0 ff ff ff 	mov    %rdi,-0x30(%rbp)
 1c3:	48 89 9d c8 ff ff ff 	mov    %rbx,-0x38(%rbp)
 1ca:	4c 89 85 a8 ff ff ff 	mov    %r8,-0x58(%rbp)
 1d1:	49 ff 47 68          	incq   0x68(%r15)
 1d5:	4d 8d 5f 68          	lea    0x68(%r15),%r11
 1d9:	e9 a0 ef ff ff       	jmp    0xfffffffffffff17e
 1de:	48 89 95 f0 ff ff ff 	mov    %rdx,-0x10(%rbp)
 1e5:	48 89 b5 d8 ff ff ff 	mov    %rsi,-0x28(%rbp)
 1ec:	48 89 bd d0 ff ff ff 	mov    %rdi,-0x30(%rbp)
 1f3:	48 89 9d c8 ff ff ff 	mov    %rbx,-0x38(%rbp)
 1fa:	4c 89 85 c0 ff ff ff 	mov    %r8,-0x40(%rbp)
 201:	4c 89 8d b0 ff ff ff 	mov    %r9,-0x50(%rbp)
 208:	49 ff 47 68          	incq   0x68(%r15)
 20c:	4d 8d 5f 68          	lea    0x68(%r15),%r11
 210:	e9 24 ef ff ff       	jmp    0xfffffffffffff139
 215:	48 89 95 f0 ff ff ff 	mov    %rdx,-0x10(%rbp)
 21c:	48 89 b5 d8 ff ff ff 	mov    %rsi,-0x28(%rbp)
 223:	48 89 bd d0 ff ff ff 	mov    %rdi,-0x30(%rbp)
 22a:	48 89 9d c8 ff ff ff 	mov    %rbx,-0x38(%rbp)
 231:	4c 89 85 c0 ff ff ff 	mov    %r8,-0x40(%rbp)
 238:	4c 89 8d b8 ff ff ff 	mov    %r9,-0x48(%rbp)
 23f:	49 ff 47 68          	incq   0x68(%r15)
 243:	4d 8d 5f 68          	lea    0x68(%r15),%r11
 247:	e9 c8 ee ff ff       	jmp    0xfffffffffffff114
 24c:	48 89 95 f0 ff ff ff 	mov    %rdx,-0x10(%rbp)
 253:	48 89 9d e0 ff ff ff 	mov    %rbx,-0x20(%rbp)
 25a:	48 89 b5 d8 ff ff ff 	mov    %rsi,-0x28(%rbp)
 261:	48 89 bd d0 ff ff ff 	mov    %rdi,-0x30(%rbp)
 268:	49 ff 47 68          	incq   0x68(%r15)
 26c:	4d 8d 5f 68          	lea    0x68(%r15),%r11
 270:	e9 4e ee ff ff       	jmp    0xfffffffffffff0c3
 275:	48 89 95 f0 ff ff ff 	mov    %rdx,-0x10(%rbp)
 27c:	48 89 9d e0 ff ff ff 	mov    %rbx,-0x20(%rbp)
 283:	48 89 b5 d8 ff ff ff 	mov    %rsi,-0x28(%rbp)
 28a:	48 89 bd d0 ff ff ff 	mov    %rdi,-0x30(%rbp)
 291:	49 ff 47 68          	incq   0x68(%r15)
 295:	4d 8d 5f 68          	lea    0x68(%r15),%r11
 299:	e9 01 ee ff ff       	jmp    0xfffffffffffff09f
