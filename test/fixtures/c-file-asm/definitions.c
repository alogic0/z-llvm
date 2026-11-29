static int hidden_data __attribute__((used)) = 17;
static int hidden_c(int x) __attribute__((used));
static int hidden_c(int x) { return x + hidden_data; }
static inline int unused_inline(int x) { return x + 77; }
extern int asm_helper(int);
__asm__(".text\n"
        ".type asm_helper,@function\nasm_helper:\n"
        "mov hidden_data(%rip), %esi\n"
        "add %esi, %edi\n"
        "jmp hidden_c\n.size asm_helper, .-asm_helper\n"
        ".pushsection .rodata.asm, \"a\", @progbits\n"
        ".globl asm_value\n.hidden asm_value\n.type asm_value,@object\n"
        "asm_value: .long 42\n.size asm_value, 4\n.popsection\n"
        ".weak opt_symbol\n.hidden opt_symbol\n"
        ".globl weak_addr\nweak_addr: lea opt_symbol(%rip), %rax\nret\n");
__asm__(".text\n.globl abs42\n.type abs42,@function\nabs42: mov asm_value(%rip), %eax\nret");
int entry(int x) { return asm_helper(x); }
