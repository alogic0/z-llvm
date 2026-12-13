target triple = "x86_64-unknown-linux-gnu"

define float @narrow64(double %x) {
entry:
  %y = fptrunc double %x to float
  ret float %y
}
define double @widen32(float %x) {
entry:
  %y = fpext float %x to double
  ret double %y
}
define float @signed_to_float(i32 %x) {
entry:
  %y = sitofp i32 %x to float
  ret float %y
}
define i32 @float_to_signed(float %x) {
entry:
  %y = fptosi float %x to i32
  ret i32 %y
}
