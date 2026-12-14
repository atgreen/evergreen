
T-loop.bin:     file format binary


Disassembly of section .data:

0000000000000000 <.data>:
   0:	55                   	push   %rbp
   1:	48 89 e5             	mov    %rsp,%rbp
   4:	48 81 ec 10 00 00 00 	sub    $0x10,%rsp
   b:	48 83 f9 02          	cmp    $0x2,%rcx
   f:	0f 85 7a 00 00 00    	jne    0x8f
  15:	48 89 bd f8 ff ff ff 	mov    %rdi,-0x8(%rbp)
  1c:	48 89 b5 f0 ff ff ff 	mov    %rsi,-0x10(%rbp)
  23:	48 8b 85 f8 ff ff ff 	mov    -0x8(%rbp),%rax
  2a:	48 8b 95 f0 ff ff ff 	mov    -0x10(%rbp),%rdx
  31:	89 c1                	mov    %eax,%ecx
  33:	09 d1                	or     %edx,%ecx
  35:	f6 c1 01             	test   $0x1,%cl
  38:	0f 85 44 00 00 00    	jne    0x82
  3e:	48 39 d0             	cmp    %rdx,%rax
  41:	0f 8d 28 00 00 00    	jge    0x6f
  47:	48 8b bd f8 ff ff ff 	mov    -0x8(%rbp),%rdi
  4e:	b9 01 00 00 00       	mov    $0x1,%ecx
  53:	48 8b 05 a6 df ff ff 	mov    -0x205a(%rip),%rax        # 0xffffffffffffe000
  5a:	ff 50 05             	call   *0x5(%rax)
  5d:	0f 82 34 00 00 00    	jb     0x97
  63:	48 89 85 f8 ff ff ff 	mov    %rax,-0x8(%rbp)
  6a:	e9 b4 ff ff ff       	jmp    0x23
  6f:	48 8b 85 f8 ff ff ff 	mov    -0x8(%rbp),%rax
  76:	b9 01 00 00 00       	mov    $0x1,%ecx
  7b:	f8                   	clc
  7c:	48 8d 65 00          	lea    0x0(%rbp),%rsp
  80:	5d                   	pop    %rbp
  81:	c3                   	ret
  82:	49 8b 47 48          	mov    0x48(%r15),%rax
  86:	49 89 47 10          	mov    %rax,0x10(%r15)
  8a:	e9 08 00 00 00       	jmp    0x97
  8f:	49 8b 47 18          	mov    0x18(%r15),%rax
  93:	49 89 47 10          	mov    %rax,0x10(%r15)
  97:	f9                   	stc
  98:	48 8d 65 00          	lea    0x0(%rbp),%rsp
  9c:	5d                   	pop    %rbp
  9d:	c3                   	ret
