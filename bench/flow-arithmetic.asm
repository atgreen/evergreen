BENCH-ARITHMETIC-SPEC.bin:     file format binary
Disassembly of section .data:
0000000000000000 <.data>:
   0:	55                   	push   %rbp
   1:	48 89 e5             	mov    %rsp,%rbp
   4:	48 81 ec 70 00 00 00 	sub    $0x70,%rsp
   b:	48 83 f9 03          	cmp    $0x3,%rcx
   f:	0f 85 21 01 00 00    	jne    0x136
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
  72:	48 f6 c7 01          	rex.W test $0x1,%dil
  76:	0f 85 ad 00 00 00    	jne    0x129
  7c:	48 89 f0             	mov    %rsi,%rax
  7f:	83 e0 0f             	and    $0xf,%eax
  82:	83 f8 07             	cmp    $0x7,%eax
  85:	0f 85 9e 00 00 00    	jne    0x129
  8b:	48 89 f0             	mov    %rsi,%rax
  8e:	83 78 f9 03          	cmpl   $0x3,-0x7(%rax)
  92:	0f 85 91 00 00 00    	jne    0x129
  98:	48 81 78 01 00 40 00 	cmpq   $0x4000,0x1(%rax)
  9f:	00
  a0:	0f 82 83 00 00 00    	jb     0x129
  a6:	48 f6 c2 01          	rex.W test $0x1,%dl
  aa:	0f 85 79 00 00 00    	jne    0x129
  b0:	48 8b 95 e8 ff ff ff 	mov    -0x18(%rbp),%rdx
  b7:	48 8b 9d f8 ff ff ff 	mov    -0x8(%rbp),%rbx
  be:	48 89 de             	mov    %rbx,%rsi
  c1:	48 89 d3             	mov    %rdx,%rbx
  c4:	48 8b 95 f0 ff ff ff 	mov    -0x10(%rbp),%rdx
  cb:	48 c7 c7 00 00 00 00 	mov    $0x0,%rdi
  d2:	49 83 7f 50 00       	cmpq   $0x0,0x50(%r15)
  d7:	0f 85 a0 00 00 00    	jne    0x17d
  dd:	48 39 f7             	cmp    %rsi,%rdi
  e0:	0f 8d 5f 00 00 00    	jge    0x145
  e6:	49 89 d0             	mov    %rdx,%r8
  e9:	49 89 f9             	mov    %rdi,%r9
  ec:	49 81 e1 fe 3f 00 00 	and    $0x3ffe,%r9
  f3:	4f 8b 44 88 09       	mov    0x9(%r8,%r9,4),%r8
  f8:	49 f6 c0 01          	rex.WB test $0x1,%r8b
  fc:	0f 85 4b 00 00 00    	jne    0x14d
 102:	48 89 d8             	mov    %rbx,%rax
 105:	4c 01 c0             	add    %r8,%rax
 108:	0f 80 3f 00 00 00    	jo     0x14d
 10e:	48 89 c3             	mov    %rax,%rbx
 111:	48 83 c7 02          	add    $0x2,%rdi
 115:	e9 b8 ff ff ff       	jmp    0xd2
 11a:	48 89 d0             	mov    %rdx,%rax
 11d:	b9 01 00 00 00       	mov    $0x1,%ecx
 122:	f8                   	clc
 123:	48 8d 65 00          	lea    0x0(%rbp),%rsp
 127:	5d                   	pop    %rbp
 128:	c3                   	ret
 129:	49 ff 47 68          	incq   0x68(%r15)
 12d:	4d 8d 5f 68          	lea    0x68(%r15),%r11
 131:	e9 3c ef ff ff       	jmp    0xfffffffffffff072
 136:	49 8b 47 18          	mov    0x18(%r15),%rax
 13a:	49 89 47 10          	mov    %rax,0x10(%r15)
 13e:	f9                   	stc
 13f:	48 8d 65 00          	lea    0x0(%rbp),%rsp
 143:	5d                   	pop    %rbp
 144:	c3                   	ret
 145:	48 89 da             	mov    %rbx,%rdx
 148:	e9 cd ff ff ff       	jmp    0x11a
 14d:	48 89 95 f0 ff ff ff 	mov    %rdx,-0x10(%rbp)
 154:	48 89 b5 d8 ff ff ff 	mov    %rsi,-0x28(%rbp)
 15b:	48 89 bd d0 ff ff ff 	mov    %rdi,-0x30(%rbp)
 162:	48 89 9d c8 ff ff ff 	mov    %rbx,-0x38(%rbp)
 169:	4c 89 85 a8 ff ff ff 	mov    %r8,-0x58(%rbp)
 170:	49 ff 47 68          	incq   0x68(%r15)
 174:	4d 8d 5f 68          	lea    0x68(%r15),%r11
 178:	e9 01 f0 ff ff       	jmp    0xfffffffffffff17e
 17d:	48 89 95 f0 ff ff ff 	mov    %rdx,-0x10(%rbp)
 184:	48 89 9d e0 ff ff ff 	mov    %rbx,-0x20(%rbp)
 18b:	48 89 b5 d8 ff ff ff 	mov    %rsi,-0x28(%rbp)
 192:	48 89 bd d0 ff ff ff 	mov    %rdi,-0x30(%rbp)
 199:	49 ff 47 68          	incq   0x68(%r15)
 19d:	4d 8d 5f 68          	lea    0x68(%r15),%r11
 1a1:	e9 f9 ee ff ff       	jmp    0xfffffffffffff09f
