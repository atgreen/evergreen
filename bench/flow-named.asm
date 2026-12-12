BENCH-NAMED-SPEC.bin:     file format binary
Disassembly of section .data:
0000000000000000 <.data>:
   0:	55                   	push   %rbp
   1:	48 89 e5             	mov    %rsp,%rbp
   4:	48 81 ec 70 00 00 00 	sub    $0x70,%rsp
   b:	48 83 f9 02          	cmp    $0x2,%rcx
   f:	0f 85 2b 01 00 00    	jne    0x140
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
  72:	48 f6 c7 01          	rex.W test $0x1,%dil
  76:	0f 85 b7 00 00 00    	jne    0x133
  7c:	48 89 f0             	mov    %rsi,%rax
  7f:	83 e0 0f             	and    $0xf,%eax
  82:	83 f8 07             	cmp    $0x7,%eax
  85:	0f 85 a8 00 00 00    	jne    0x133
  8b:	48 89 f0             	mov    %rsi,%rax
  8e:	83 78 f9 03          	cmpl   $0x3,-0x7(%rax)
  92:	0f 85 9b 00 00 00    	jne    0x133
  98:	48 81 78 01 00 40 00 	cmpq   $0x4000,0x1(%rax)
  9f:	00
  a0:	0f 82 8d 00 00 00    	jb     0x133
  a6:	48 c7 c2 00 00 00 00 	mov    $0x0,%rdx
  ad:	48 8b 9d f8 ff ff ff 	mov    -0x8(%rbp),%rbx
  b4:	48 89 de             	mov    %rbx,%rsi
  b7:	48 89 d3             	mov    %rdx,%rbx
  ba:	48 8b 95 f0 ff ff ff 	mov    -0x10(%rbp),%rdx
  c1:	48 c7 c7 00 00 00 00 	mov    $0x0,%rdi
  c8:	49 83 7f 50 00       	cmpq   $0x0,0x50(%r15)
  cd:	0f 85 b4 00 00 00    	jne    0x187
  d3:	48 39 f7             	cmp    %rsi,%rdi
  d6:	0f 8d 73 00 00 00    	jge    0x14f
  dc:	49 89 d0             	mov    %rdx,%r8
  df:	49 89 f9             	mov    %rdi,%r9
  e2:	49 81 e1 fe 3f 00 00 	and    $0x3ffe,%r9
  e9:	4f 8b 44 88 09       	mov    0x9(%r8,%r9,4),%r8
  ee:	4c 8b 1d 0b cf ff ff 	mov    -0x30f5(%rip),%r11        # 0xffffffffffffd000
  f5:	4c 3b 1d 04 0f 00 00 	cmp    0xf04(%rip),%r11        # 0x1000
  fc:	0f 85 55 00 00 00    	jne    0x157
 102:	49 f6 c0 01          	rex.WB test $0x1,%r8b
 106:	0f 85 4b 00 00 00    	jne    0x157
 10c:	48 89 d8             	mov    %rbx,%rax
 10f:	4c 01 c0             	add    %r8,%rax
 112:	0f 80 3f 00 00 00    	jo     0x157
 118:	48 89 c3             	mov    %rax,%rbx
 11b:	48 83 c7 02          	add    $0x2,%rdi
 11f:	e9 a4 ff ff ff       	jmp    0xc8
 124:	48 89 d0             	mov    %rdx,%rax
 127:	b9 01 00 00 00       	mov    $0x1,%ecx
 12c:	f8                   	clc
 12d:	48 8d 65 00          	lea    0x0(%rbp),%rsp
 131:	5d                   	pop    %rbp
 132:	c3                   	ret
 133:	49 ff 47 68          	incq   0x68(%r15)
 137:	4d 8d 5f 68          	lea    0x68(%r15),%r11
 13b:	e9 32 ef ff ff       	jmp    0xfffffffffffff072
 140:	49 8b 47 18          	mov    0x18(%r15),%rax
 144:	49 89 47 10          	mov    %rax,0x10(%r15)
 148:	f9                   	stc
 149:	48 8d 65 00          	lea    0x0(%rbp),%rsp
 14d:	5d                   	pop    %rbp
 14e:	c3                   	ret
 14f:	48 89 da             	mov    %rbx,%rdx
 152:	e9 cd ff ff ff       	jmp    0x124
 157:	48 89 95 f0 ff ff ff 	mov    %rdx,-0x10(%rbp)
 15e:	48 89 b5 d8 ff ff ff 	mov    %rsi,-0x28(%rbp)
 165:	48 89 bd d0 ff ff ff 	mov    %rdi,-0x30(%rbp)
 16c:	48 89 9d c8 ff ff ff 	mov    %rbx,-0x38(%rbp)
 173:	4c 89 85 a8 ff ff ff 	mov    %r8,-0x58(%rbp)
 17a:	49 ff 47 68          	incq   0x68(%r15)
 17e:	4d 8d 5f 68          	lea    0x68(%r15),%r11
 182:	e9 08 f0 ff ff       	jmp    0xfffffffffffff18f
 187:	48 89 95 f0 ff ff ff 	mov    %rdx,-0x10(%rbp)
 18e:	48 89 9d e0 ff ff ff 	mov    %rbx,-0x20(%rbp)
 195:	48 89 b5 d8 ff ff ff 	mov    %rsi,-0x28(%rbp)
 19c:	48 89 bd d0 ff ff ff 	mov    %rdi,-0x30(%rbp)
 1a3:	49 ff 47 68          	incq   0x68(%r15)
 1a7:	4d 8d 5f 68          	lea    0x68(%r15),%r11
 1ab:	e9 00 ef ff ff       	jmp    0xfffffffffffff0b0
