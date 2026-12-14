
T-step8.bin:     file format binary


Disassembly of section .data:

0000000000000000 <.data>:
   0:	55                   	push   %rbp
   1:	48 89 e5             	mov    %rsp,%rbp
   4:	48 81 ec 10 00 00 00 	sub    $0x10,%rsp
   b:	48 83 f9 01          	cmp    $0x1,%rcx
   f:	0f 85 fe 00 00 00    	jne    0x113
  15:	48 89 bd f8 ff ff ff 	mov    %rdi,-0x8(%rbp)
  1c:	31 c0                	xor    %eax,%eax
  1e:	48 89 85 f0 ff ff ff 	mov    %rax,-0x10(%rbp)
  25:	48 b8 02 00 00 00 00 	movabs $0x2,%rax
  2c:	00 00 00
  2f:	48 89 85 f0 ff ff ff 	mov    %rax,-0x10(%rbp)
  36:	48 8b 85 f8 ff ff ff 	mov    -0x8(%rbp),%rax
  3d:	48 8b 95 f0 ff ff ff 	mov    -0x10(%rbp),%rdx
  44:	a8 01                	test   $0x1,%al
  46:	0f 85 a8 00 00 00    	jne    0xf4
  4c:	f6 c2 01             	test   $0x1,%dl
  4f:	0f 85 9f 00 00 00    	jne    0xf4
  55:	48 01 d0             	add    %rdx,%rax
  58:	0f 80 96 00 00 00    	jo     0xf4
  5e:	48 89 85 f8 ff ff ff 	mov    %rax,-0x8(%rbp)
  65:	49 81 7f 08 05 00 00 	cmpq   $0x5,0x8(%r15)
  6c:	00
  6d:	0f 83 17 00 00 00    	jae    0x8a
  73:	be 05 00 00 00       	mov    $0x5,%esi
  78:	4c 89 ff             	mov    %r15,%rdi
  7b:	41 ff 97 80 00 00 00 	call   *0x80(%r15)
  82:	85 c0                	test   %eax,%eax
  84:	0f 85 7c 00 00 00    	jne    0x106
  8a:	4d 8b 1f             	mov    (%r15),%r11
  8d:	48 8b 85 f0 ff ff ff 	mov    -0x10(%rbp),%rax
  94:	49 89 83 00 00 00 00 	mov    %rax,0x0(%r11)
  9b:	48 8b 85 f0 ff ff ff 	mov    -0x10(%rbp),%rax
  a2:	49 89 83 08 00 00 00 	mov    %rax,0x8(%r11)
  a9:	48 8b 85 f0 ff ff ff 	mov    -0x10(%rbp),%rax
  b0:	49 89 83 10 00 00 00 	mov    %rax,0x10(%r11)
  b7:	48 8b 85 f0 ff ff ff 	mov    -0x10(%rbp),%rax
  be:	49 89 83 18 00 00 00 	mov    %rax,0x18(%r11)
  c5:	48 8b 85 f0 ff ff ff 	mov    -0x10(%rbp),%rax
  cc:	49 89 83 20 00 00 00 	mov    %rax,0x20(%r11)
  d3:	48 8b 85 f8 ff ff ff 	mov    -0x8(%rbp),%rax
  da:	48 8b 95 f0 ff ff ff 	mov    -0x10(%rbp),%rdx
  e1:	4c 8b 85 f0 ff ff ff 	mov    -0x10(%rbp),%r8
  e8:	b9 08 00 00 00       	mov    $0x8,%ecx
  ed:	f8                   	clc
  ee:	48 8d 65 00          	lea    0x0(%rbp),%rsp
  f2:	5d                   	pop    %rbp
  f3:	c3                   	ret
  f4:	e9 00 00 00 00       	jmp    0xf9
  f9:	49 8b 47 48          	mov    0x48(%r15),%rax
  fd:	49 89 47 10          	mov    %rax,0x10(%r15)
 101:	e9 15 00 00 00       	jmp    0x11b
 106:	49 8b 47 40          	mov    0x40(%r15),%rax
 10a:	49 89 47 10          	mov    %rax,0x10(%r15)
 10e:	e9 08 00 00 00       	jmp    0x11b
 113:	49 8b 47 18          	mov    0x18(%r15),%rax
 117:	49 89 47 10          	mov    %rax,0x10(%r15)
 11b:	f9                   	stc
 11c:	48 8d 65 00          	lea    0x0(%rbp),%rsp
 120:	5d                   	pop    %rbp
 121:	c3                   	ret
