
T-loop.bin:     file format binary


Disassembly of section .data:

0000000000000000 <.data>:
   0:	55                   	push   rbp
   1:	48 89 e5             	mov    rbp,rsp
   4:	48 81 ec 10 00 00 00 	sub    rsp,0x10
   b:	48 83 f9 02          	cmp    rcx,0x2
   f:	0f 85 7a 00 00 00    	jne    0x8f
  15:	48 89 bd f8 ff ff ff 	mov    QWORD PTR [rbp-0x8],rdi
  1c:	48 89 b5 f0 ff ff ff 	mov    QWORD PTR [rbp-0x10],rsi
  23:	48 8b 85 f8 ff ff ff 	mov    rax,QWORD PTR [rbp-0x8]
  2a:	48 8b 95 f0 ff ff ff 	mov    rdx,QWORD PTR [rbp-0x10]
  31:	89 c1                	mov    ecx,eax
  33:	09 d1                	or     ecx,edx
  35:	f6 c1 01             	test   cl,0x1
  38:	0f 85 44 00 00 00    	jne    0x82
  3e:	48 39 d0             	cmp    rax,rdx
  41:	0f 8d 28 00 00 00    	jge    0x6f
  47:	48 8b bd f8 ff ff ff 	mov    rdi,QWORD PTR [rbp-0x8]
  4e:	b9 01 00 00 00       	mov    ecx,0x1
  53:	48 8b 05 a6 df ff ff 	mov    rax,QWORD PTR [rip+0xffffffffffffdfa6]        # 0xffffffffffffe000
  5a:	ff 50 05             	call   QWORD PTR [rax+0x5]
  5d:	0f 82 34 00 00 00    	jb     0x97
  63:	48 89 85 f8 ff ff ff 	mov    QWORD PTR [rbp-0x8],rax
  6a:	e9 b4 ff ff ff       	jmp    0x23
  6f:	48 8b 85 f8 ff ff ff 	mov    rax,QWORD PTR [rbp-0x8]
  76:	b9 01 00 00 00       	mov    ecx,0x1
  7b:	f8                   	clc
  7c:	48 8d 65 00          	lea    rsp,[rbp+0x0]
  80:	5d                   	pop    rbp
  81:	c3                   	ret
  82:	49 8b 47 48          	mov    rax,QWORD PTR [r15+0x48]
  86:	49 89 47 10          	mov    QWORD PTR [r15+0x10],rax
  8a:	e9 08 00 00 00       	jmp    0x97
  8f:	49 8b 47 18          	mov    rax,QWORD PTR [r15+0x18]
  93:	49 89 47 10          	mov    QWORD PTR [r15+0x10],rax
  97:	f9                   	stc
  98:	48 8d 65 00          	lea    rsp,[rbp+0x0]
  9c:	5d                   	pop    rbp
  9d:	c3                   	ret

T-step1.bin:     file format binary


Disassembly of section .data:

0000000000000000 <.data>:
   0:	55                   	push   rbp
   1:	48 89 e5             	mov    rbp,rsp
   4:	48 81 ec 10 00 00 00 	sub    rsp,0x10
   b:	48 83 f9 01          	cmp    rcx,0x1
   f:	0f 85 75 00 00 00    	jne    0x8a
  15:	48 89 bd f8 ff ff ff 	mov    QWORD PTR [rbp-0x8],rdi
  1c:	31 c0                	xor    eax,eax
  1e:	48 89 85 f0 ff ff ff 	mov    QWORD PTR [rbp-0x10],rax
  25:	48 b8 02 00 00 00 00 	movabs rax,0x2
  2c:	00 00 00
  2f:	48 89 85 f0 ff ff ff 	mov    QWORD PTR [rbp-0x10],rax
  36:	48 8b 85 f8 ff ff ff 	mov    rax,QWORD PTR [rbp-0x8]
  3d:	48 8b 95 f0 ff ff ff 	mov    rdx,QWORD PTR [rbp-0x10]
  44:	a8 01                	test   al,0x1
  46:	0f 85 2c 00 00 00    	jne    0x78
  4c:	f6 c2 01             	test   dl,0x1
  4f:	0f 85 23 00 00 00    	jne    0x78
  55:	48 01 d0             	add    rax,rdx
  58:	0f 80 1a 00 00 00    	jo     0x78
  5e:	48 89 85 f8 ff ff ff 	mov    QWORD PTR [rbp-0x8],rax
  65:	48 8b 85 f8 ff ff ff 	mov    rax,QWORD PTR [rbp-0x8]
  6c:	b9 01 00 00 00       	mov    ecx,0x1
  71:	f8                   	clc
  72:	48 8d 65 00          	lea    rsp,[rbp+0x0]
  76:	5d                   	pop    rbp
  77:	c3                   	ret
  78:	e9 00 00 00 00       	jmp    0x7d
  7d:	49 8b 47 48          	mov    rax,QWORD PTR [r15+0x48]
  81:	49 89 47 10          	mov    QWORD PTR [r15+0x10],rax
  85:	e9 08 00 00 00       	jmp    0x92
  8a:	49 8b 47 18          	mov    rax,QWORD PTR [r15+0x18]
  8e:	49 89 47 10          	mov    QWORD PTR [r15+0x10],rax
  92:	f9                   	stc
  93:	48 8d 65 00          	lea    rsp,[rbp+0x0]
  97:	5d                   	pop    rbp
  98:	c3                   	ret

B-loop.bin:     file format binary


Disassembly of section .data:

0000000000000000 <.data>:
   0:	55                   	push   rbp
   1:	48 89 e5             	mov    rbp,rsp
   4:	48 81 ec 10 00 00 00 	sub    rsp,0x10
   b:	48 83 f9 02          	cmp    rcx,0x2
   f:	0f 85 a5 00 00 00    	jne    0xba
  15:	31 c0                	xor    eax,eax
  17:	48 89 bd f8 ff ff ff 	mov    QWORD PTR [rbp-0x8],rdi
  1e:	48 89 b5 f0 ff ff ff 	mov    QWORD PTR [rbp-0x10],rsi
  25:	48 f6 c7 01          	rex.W test dil,0x1
  29:	0f 85 7e 00 00 00    	jne    0xad
  2f:	48 f6 c6 01          	rex.W test sil,0x1
  33:	0f 85 74 00 00 00    	jne    0xad
  39:	48 8b 95 f8 ff ff ff 	mov    rdx,QWORD PTR [rbp-0x8]
  40:	48 8b 9d f0 ff ff ff 	mov    rbx,QWORD PTR [rbp-0x10]
  47:	48 f6 c2 01          	rex.W test dl,0x1
  4b:	0f 85 78 00 00 00    	jne    0xc9
  51:	48 39 da             	cmp    rdx,rbx
  54:	0f 8d 44 00 00 00    	jge    0x9e
  5a:	48 89 95 f8 ff ff ff 	mov    QWORD PTR [rbp-0x8],rdx
  61:	48 89 9d f0 ff ff ff 	mov    QWORD PTR [rbp-0x10],rbx
  68:	48 8b bd f8 ff ff ff 	mov    rdi,QWORD PTR [rbp-0x8]
  6f:	b9 01 00 00 00       	mov    ecx,0x1
  74:	48 8b 05 85 bf ff ff 	mov    rax,QWORD PTR [rip+0xffffffffffffbf85]        # 0xffffffffffffc000
  7b:	ff 50 05             	call   QWORD PTR [rax+0x5]
  7e:	0f 82 3e 00 00 00    	jb     0xc2
  84:	48 89 85 f8 ff ff ff 	mov    QWORD PTR [rbp-0x8],rax
  8b:	48 8b 95 f8 ff ff ff 	mov    rdx,QWORD PTR [rbp-0x8]
  92:	48 8b 9d f0 ff ff ff 	mov    rbx,QWORD PTR [rbp-0x10]
  99:	e9 a9 ff ff ff       	jmp    0x47
  9e:	48 89 d0             	mov    rax,rdx
  a1:	b9 01 00 00 00       	mov    ecx,0x1
  a6:	f8                   	clc
  a7:	48 8d 65 00          	lea    rsp,[rbp+0x0]
  ab:	5d                   	pop    rbp
  ac:	c3                   	ret
  ad:	49 ff 47 68          	inc    QWORD PTR [r15+0x68]
  b1:	4d 8d 5f 68          	lea    r11,[r15+0x68]
  b5:	e9 69 ef ff ff       	jmp    0xfffffffffffff023
  ba:	49 8b 47 18          	mov    rax,QWORD PTR [r15+0x18]
  be:	49 89 47 10          	mov    QWORD PTR [r15+0x10],rax
  c2:	f9                   	stc
  c3:	48 8d 65 00          	lea    rsp,[rbp+0x0]
  c7:	5d                   	pop    rbp
  c8:	c3                   	ret
  c9:	48 89 95 f8 ff ff ff 	mov    QWORD PTR [rbp-0x8],rdx
  d0:	48 89 9d f0 ff ff ff 	mov    QWORD PTR [rbp-0x10],rbx
  d7:	49 ff 47 68          	inc    QWORD PTR [r15+0x68]
  db:	4d 8d 5f 68          	lea    r11,[r15+0x68]
  df:	e9 3f ef ff ff       	jmp    0xfffffffffffff023

B-step1.bin:     file format binary


Disassembly of section .data:

0000000000000000 <.data>:
   0:	55                   	push   rbp
   1:	48 89 e5             	mov    rbp,rsp
   4:	48 81 ec 10 00 00 00 	sub    rsp,0x10
   b:	48 83 f9 01          	cmp    rcx,0x1
   f:	0f 85 3a 00 00 00    	jne    0x4f
  15:	31 c0                	xor    eax,eax
  17:	48 89 bd f8 ff ff ff 	mov    QWORD PTR [rbp-0x8],rdi
  1e:	48 89 85 f0 ff ff ff 	mov    QWORD PTR [rbp-0x10],rax
  25:	48 8b 95 f8 ff ff ff 	mov    rdx,QWORD PTR [rbp-0x8]
  2c:	48 f6 c2 01          	rex.W test dl,0x1
  30:	0f 85 31 00 00 00    	jne    0x67
  36:	48 83 c2 02          	add    rdx,0x2
  3a:	0f 80 1e 00 00 00    	jo     0x5e
  40:	48 89 d0             	mov    rax,rdx
  43:	b9 01 00 00 00       	mov    ecx,0x1
  48:	f8                   	clc
  49:	48 8d 65 00          	lea    rsp,[rbp+0x0]
  4d:	5d                   	pop    rbp
  4e:	c3                   	ret
  4f:	49 8b 47 18          	mov    rax,QWORD PTR [r15+0x18]
  53:	49 89 47 10          	mov    QWORD PTR [r15+0x10],rax
  57:	f9                   	stc
  58:	48 8d 65 00          	lea    rsp,[rbp+0x0]
  5c:	5d                   	pop    rbp
  5d:	c3                   	ret
  5e:	48 83 ea 02          	sub    rdx,0x2
  62:	e9 00 00 00 00       	jmp    0x67
  67:	48 89 95 f8 ff ff ff 	mov    QWORD PTR [rbp-0x8],rdx
  6e:	48 c7 c0 02 00 00 00 	mov    rax,0x2
  75:	48 89 85 f0 ff ff ff 	mov    QWORD PTR [rbp-0x10],rax
  7c:	49 ff 47 68          	inc    QWORD PTR [r15+0x68]
  80:	4d 8d 5f 68          	lea    r11,[r15+0x68]
  84:	e9 ad ef ff ff       	jmp    0xfffffffffffff036

O-loop.bin:     file format binary


Disassembly of section .data:

0000000000000000 <.data>:
   0:	55                   	push   rbp
   1:	48 89 e5             	mov    rbp,rsp
   4:	48 81 ec 10 00 00 00 	sub    rsp,0x10
   b:	48 83 f9 02          	cmp    rcx,0x2
   f:	0f 85 92 00 00 00    	jne    0xa7
  15:	31 c0                	xor    eax,eax
  17:	48 89 bd f8 ff ff ff 	mov    QWORD PTR [rbp-0x8],rdi
  1e:	48 89 b5 f0 ff ff ff 	mov    QWORD PTR [rbp-0x10],rsi
  25:	48 f6 c7 01          	rex.W test dil,0x1
  29:	0f 85 6b 00 00 00    	jne    0x9a
  2f:	48 f6 c6 01          	rex.W test sil,0x1
  33:	0f 85 61 00 00 00    	jne    0x9a
  39:	48 89 fa             	mov    rdx,rdi
  3c:	48 89 f3             	mov    rbx,rsi
  3f:	48 f6 c2 01          	rex.W test dl,0x1
  43:	0f 85 6d 00 00 00    	jne    0xb6
  49:	48 39 da             	cmp    rdx,rbx
  4c:	0f 8d 39 00 00 00    	jge    0x8b
  52:	48 89 9d f0 ff ff ff 	mov    QWORD PTR [rbp-0x10],rbx
  59:	48 89 d7             	mov    rdi,rdx
  5c:	b9 01 00 00 00       	mov    ecx,0x1
  61:	48 8b 05 98 bf ff ff 	mov    rax,QWORD PTR [rip+0xffffffffffffbf98]        # 0xffffffffffffc000
  68:	ff 50 05             	call   QWORD PTR [rax+0x5]
  6b:	0f 82 3e 00 00 00    	jb     0xaf
  71:	48 89 85 f8 ff ff ff 	mov    QWORD PTR [rbp-0x8],rax
  78:	48 8b 95 f8 ff ff ff 	mov    rdx,QWORD PTR [rbp-0x8]
  7f:	48 8b 9d f0 ff ff ff 	mov    rbx,QWORD PTR [rbp-0x10]
  86:	e9 b4 ff ff ff       	jmp    0x3f
  8b:	48 89 d0             	mov    rax,rdx
  8e:	b9 01 00 00 00       	mov    ecx,0x1
  93:	f8                   	clc
  94:	48 8d 65 00          	lea    rsp,[rbp+0x0]
  98:	5d                   	pop    rbp
  99:	c3                   	ret
  9a:	49 ff 47 68          	inc    QWORD PTR [r15+0x68]
  9e:	4d 8d 5f 68          	lea    r11,[r15+0x68]
  a2:	e9 7c ef ff ff       	jmp    0xfffffffffffff023
  a7:	49 8b 47 18          	mov    rax,QWORD PTR [r15+0x18]
  ab:	49 89 47 10          	mov    QWORD PTR [r15+0x10],rax
  af:	f9                   	stc
  b0:	48 8d 65 00          	lea    rsp,[rbp+0x0]
  b4:	5d                   	pop    rbp
  b5:	c3                   	ret
  b6:	48 89 95 f8 ff ff ff 	mov    QWORD PTR [rbp-0x8],rdx
  bd:	48 89 9d f0 ff ff ff 	mov    QWORD PTR [rbp-0x10],rbx
  c4:	49 ff 47 68          	inc    QWORD PTR [r15+0x68]
  c8:	4d 8d 5f 68          	lea    r11,[r15+0x68]
  cc:	e9 52 ef ff ff       	jmp    0xfffffffffffff023

O-step1.bin:     file format binary


Disassembly of section .data:

0000000000000000 <.data>:
   0:	55                   	push   rbp
   1:	48 89 e5             	mov    rbp,rsp
   4:	48 81 ec 10 00 00 00 	sub    rsp,0x10
   b:	48 83 f9 01          	cmp    rcx,0x1
   f:	0f 85 33 00 00 00    	jne    0x48
  15:	31 c0                	xor    eax,eax
  17:	48 89 bd f8 ff ff ff 	mov    QWORD PTR [rbp-0x8],rdi
  1e:	48 89 85 f0 ff ff ff 	mov    QWORD PTR [rbp-0x10],rax
  25:	48 f6 c7 01          	rex.W test dil,0x1
  29:	0f 85 31 00 00 00    	jne    0x60
  2f:	48 83 c7 02          	add    rdi,0x2
  33:	0f 80 1e 00 00 00    	jo     0x57
  39:	48 89 f8             	mov    rax,rdi
  3c:	b9 01 00 00 00       	mov    ecx,0x1
  41:	f8                   	clc
  42:	48 8d 65 00          	lea    rsp,[rbp+0x0]
  46:	5d                   	pop    rbp
  47:	c3                   	ret
  48:	49 8b 47 18          	mov    rax,QWORD PTR [r15+0x18]
  4c:	49 89 47 10          	mov    QWORD PTR [r15+0x10],rax
  50:	f9                   	stc
  51:	48 8d 65 00          	lea    rsp,[rbp+0x0]
  55:	5d                   	pop    rbp
  56:	c3                   	ret
  57:	48 83 ef 02          	sub    rdi,0x2
  5b:	e9 00 00 00 00       	jmp    0x60
  60:	48 89 bd f8 ff ff ff 	mov    QWORD PTR [rbp-0x8],rdi
  67:	48 c7 c0 02 00 00 00 	mov    rax,0x2
  6e:	48 89 85 f0 ff ff ff 	mov    QWORD PTR [rbp-0x10],rax
  75:	49 ff 47 68          	inc    QWORD PTR [r15+0x68]
  79:	4d 8d 5f 68          	lea    r11,[r15+0x68]
  7d:	e9 b4 ef ff ff       	jmp    0xfffffffffffff036
SBCL 2.6.10-1.fc44
; CHAIN
; Size: 77 bytes. Origin: #xB800BE91C0
; 1C0:       8F4508           POP QWORD PTR [RBP+8]
; 1C3:       83F904           CMP ECX, 4
; 1C6:       7543             JNE L3
; 1C8:       488D65F8         LEA RSP, [RBP-8]
; 1CC:       40F6C701         TEST DIL, 1
; 1D0:       7509             JNE L0
; 1D2:       40F6C601         TEST SIL, 1
; 1D6:       742B             JE L2
; 1D8:       CC5E             INT3 94                         ; OBJECT-NOT-FIXNUM-ERROR
; 1DA:       18               BYTE #X18                       ; RSI(d)
; 1DB: L0:   CC5E             INT3 94                         ; OBJECT-NOT-FIXNUM-ERROR
; 1DD:       1C               BYTE #X1C                       ; RDI(d)
; 1DE:       EB23             JMP L2
; 1E0: L1:   488975F8         MOV [RBP-8], RSI
; 1E4:       4883EC10         SUB RSP, 16
; 1E8:       B902000000       MOV ECX, 2
; 1ED:       48892C24         MOV [RSP], RBP
; 1F1:       488BEC           MOV RBP, RSP
; 1F4:       498B442429       MOV RAX, [R12+41]               ; LISP-LINKAGE-TABLE
; 1F9:       FF90D0DD0000     CALL [RAX+56784]                ; STEP-ONE
; 1FF:       488B75F8         MOV RSI, [RBP-8]
; 203: L2:   4839F7           CMP RDI, RSI
; 206:       7CD8             JL L1
; 208:       C9               LEAVE
; 209:       F8               CLC
; 20A:       C3               RET
; 20B: L3:   CC0F             INT3 15                         ; Invalid argument count trap
; STEP-ONE
; Size: 34 bytes. Origin: #xB800BE9150
; 50:       8F4508           POP QWORD PTR [RBP+8]
; 53:       83F902           CMP ECX, 2
; 56:       7515             JNE L1
; 58:       488BE5           MOV RSP, RBP
; 5B:       40F6C701         TEST DIL, 1
; 5F:       7403             JE L0
; 61:       CC5E             INT3 94                          ; OBJECT-NOT-FIXNUM-ERROR
; 63:       1C               BYTE #X1C                        ; RDI(d)
; 64: L0:   4883C702         ADD RDI, 2
; 68:       7005             JO L2
; 6A:       C9               LEAVE
; 6B:       F8               CLC
; 6C:       C3               RET
; 6D: L1:   CC0F             INT3 15                          ; Invalid argument count trap
; 6F: L2:   CC2F             INT3 47                          ; ADD-SUB-OVERFLOW-ERROR
; 71:       1C               BYTE #X1C                        ; RDI(d)
