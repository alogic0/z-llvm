target triple = "x86_64-unknown-linux-gnu"

declare double @llvm.fma.f64(double, double, double)
declare float @llvm.fma.f32(float, float, float)
define double @fused64(double %x, double %y, double %z) {
entry:
  %r = call double @llvm.fma.f64(double %x, double %y, double %z)
  ret double %r
}
define double @separate64(double %x, double %y, double %z) {
entry:
  %p = fmul double %x, %y
  %r = fadd double %p, %z
  ret double %r
}
define float @fused32(float %x, float %y, float %z) {
entry:
  %r = call float @llvm.fma.f32(float %x, float %y, float %z)
  ret float %r
}
define float @separate32(float %x, float %y, float %z) {
entry:
  %p = fmul float %x, %y
  %r = fadd float %p, %z
  ret float %r
}
