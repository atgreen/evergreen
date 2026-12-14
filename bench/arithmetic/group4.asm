BENCH-ARITHMETIC-EGCL.bin:     file format binary
Disassembly of section .data:
0000000000000000 <.data>:
   0:	55                   	push   %rbp
   1:	48 89 e5             	mov    %rsp,%rbp
   4:	48 81 ec 60 00 00 00 	sub    $0x60,%rsp
   b:	48 83 f9 03          	cmp    $0x3,%rcx
   f:	0f 85 ab 01 00 00    	jne    0x1c0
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
  64:	48 f6 c7 01          	rex.W test $0x1,%dil
  68:	0f 85 45 01 00 00    	jne    0x1b3
  6e:	48 81 ff 00 00 00 00 	cmp    $0x0,%rdi
  75:	0f 8c 38 01 00 00    	jl     0x1b3
  7b:	48 81 ff 00 00 00 01 	cmp    $0x1000000,%rdi
  82:	0f 8f 2b 01 00 00    	jg     0x1b3
  88:	48 89 f0             	mov    %rsi,%rax
  8b:	83 e0 0f             	and    $0xf,%eax
  8e:	83 f8 07             	cmp    $0x7,%eax
  91:	0f 85 1c 01 00 00    	jne    0x1b3
  97:	48 89 f0             	mov    %rsi,%rax
  9a:	83 78 f9 03          	cmpl   $0x3,-0x7(%rax)
  9e:	0f 85 0f 01 00 00    	jne    0x1b3
  a4:	48 81 78 01 00 40 00 	cmpq   $0x4000,0x1(%rax)
  ab:	00
  ac:	0f 82 01 01 00 00    	jb     0x1b3
  b2:	48 f6 c2 01          	rex.W test $0x1,%dl
  b6:	0f 85 f7 00 00 00    	jne    0x1b3
  bc:	48 8b 95 e8 ff ff ff 	mov    -0x18(%rbp),%rdx
  c3:	48 8b 9d f8 ff ff ff 	mov    -0x8(%rbp),%rbx
  ca:	48 89 de             	mov    %rbx,%rsi
  cd:	48 89 d3             	mov    %rdx,%rbx
  d0:	48 8b 95 f0 ff ff ff 	mov    -0x10(%rbp),%rdx
  d7:	48 c7 c7 00 00 00 00 	mov    $0x0,%rdi
  de:	e9 98 00 00 00       	jmp    0x17b
  e3:	49 89 f8             	mov    %rdi,%r8
  e6:	49 81 e0 fe 3f 00 00 	and    $0x3ffe,%r8
  ed:	4e 8b 44 82 09       	mov    0x9(%rdx,%r8,4),%r8
  f2:	49 f6 c0 01          	rex.WB test $0x1,%r8b
  f6:	0f 85 24 01 00 00    	jne    0x220
  fc:	4c 01 c3             	add    %r8,%rbx
  ff:	0f 80 ea 00 00 00    	jo     0x1ef
 105:	48 83 c7 02          	add    $0x2,%rdi
 109:	49 89 f8             	mov    %rdi,%r8
 10c:	49 81 e0 fe 3f 00 00 	and    $0x3ffe,%r8
 113:	4e 8b 44 82 09       	mov    0x9(%rdx,%r8,4),%r8
 118:	49 f6 c0 01          	rex.WB test $0x1,%r8b
 11c:	0f 85 fe 00 00 00    	jne    0x220
 122:	4c 01 c3             	add    %r8,%rbx
 125:	0f 80 bc 00 00 00    	jo     0x1e7
 12b:	48 83 c7 02          	add    $0x2,%rdi
 12f:	49 89 f8             	mov    %rdi,%r8
 132:	49 81 e0 fe 3f 00 00 	and    $0x3ffe,%r8
 139:	4e 8b 44 82 09       	mov    0x9(%rdx,%r8,4),%r8
 13e:	49 f6 c0 01          	rex.WB test $0x1,%r8b
 142:	0f 85 d8 00 00 00    	jne    0x220
 148:	4c 01 c3             	add    %r8,%rbx
 14b:	0f 80 8e 00 00 00    	jo     0x1df
 151:	48 83 c7 02          	add    $0x2,%rdi
 155:	49 89 f8             	mov    %rdi,%r8
 158:	49 81 e0 fe 3f 00 00 	and    $0x3ffe,%r8
 15f:	4e 8b 44 82 09       	mov    0x9(%rdx,%r8,4),%r8
 164:	49 f6 c0 01          	rex.WB test $0x1,%r8b
 168:	0f 85 b2 00 00 00    	jne    0x220
 16e:	4c 01 c3             	add    %r8,%rbx
 171:	0f 80 60 00 00 00    	jo     0x1d7
 177:	48 83 c7 02          	add    $0x2,%rdi
 17b:	49 83 7f 50 00       	cmpq   $0x0,0x50(%r15)
 180:	0f 85 71 00 00 00    	jne    0x1f7
 186:	48 39 f7             	cmp    %rsi,%rdi
 189:	0f 8d 40 00 00 00    	jge    0x1cf
 18f:	48 89 f0             	mov    %rsi,%rax
 192:	48 29 f8             	sub    %rdi,%rax
 195:	48 83 f8 08          	cmp    $0x8,%rax
 199:	0f 83 44 ff ff ff    	jae    0xe3
 19f:	e9 b1 ff ff ff       	jmp    0x155
 1a4:	48 89 d0             	mov    %rdx,%rax
 1a7:	b9 01 00 00 00       	mov    $0x1,%ecx
 1ac:	f8                   	clc
 1ad:	48 8d 65 00          	lea    0x0(%rbp),%rsp
 1b1:	5d                   	pop    %rbp
 1b2:	c3                   	ret
 1b3:	49 ff 47 68          	incq   0x68(%r15)
 1b7:	4d 8d 5f 68          	lea    0x68(%r15),%r11
 1bb:	e9 a4 ee ff ff       	jmp    0xfffffffffffff064
 1c0:	49 8b 47 18          	mov    0x18(%r15),%rax
 1c4:	49 89 47 10          	mov    %rax,0x10(%r15)
 1c8:	f9                   	stc
 1c9:	48 8d 65 00          	lea    0x0(%rbp),%rsp
 1cd:	5d                   	pop    %rbp
 1ce:	c3                   	ret
 1cf:	48 89 da             	mov    %rbx,%rdx
 1d2:	e9 cd ff ff ff       	jmp    0x1a4
 1d7:	4c 29 c3             	sub    %r8,%rbx
 1da:	e9 41 00 00 00       	jmp    0x220
 1df:	4c 29 c3             	sub    %r8,%rbx
 1e2:	e9 39 00 00 00       	jmp    0x220
 1e7:	4c 29 c3             	sub    %r8,%rbx
 1ea:	e9 31 00 00 00       	jmp    0x220
 1ef:	4c 29 c3             	sub    %r8,%rbx
 1f2:	e9 29 00 00 00       	jmp    0x220
 1f7:	48 89 95 f0 ff ff ff 	mov    %rdx,-0x10(%rbp)
 1fe:	48 89 9d e0 ff ff ff 	mov    %rbx,-0x20(%rbp)
 205:	48 89 b5 d8 ff ff ff 	mov    %rsi,-0x28(%rbp)
 20c:	48 89 bd d0 ff ff ff 	mov    %rdi,-0x30(%rbp)
 213:	49 ff 47 68          	incq   0x68(%r15)
 217:	4d 8d 5f 68          	lea    0x68(%r15),%r11
 21b:	e9 71 ee ff ff       	jmp    0xfffffffffffff091
 220:	48 89 95 f0 ff ff ff 	mov    %rdx,-0x10(%rbp)
 227:	48 89 9d e0 ff ff ff 	mov    %rbx,-0x20(%rbp)
 22e:	48 89 b5 d8 ff ff ff 	mov    %rsi,-0x28(%rbp)
 235:	48 89 bd d0 ff ff ff 	mov    %rdi,-0x30(%rbp)
 23c:	4c 89 85 b8 ff ff ff 	mov    %r8,-0x48(%rbp)
 243:	49 ff 47 68          	incq   0x68(%r15)
 247:	4d 8d 5f 68          	lea    0x68(%r15),%r11
 24b:	e9 04 ef ff ff       	jmp    0xfffffffffffff154
