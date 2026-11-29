extern int entry(int), abs42(void);
extern const int asm_value;
extern void *weak_addr(void);
int main(void) {
    return entry(8) != 42 || abs42() != 42 || asm_value != 42 || weak_addr() != 0;
}
