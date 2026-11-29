source_filename = "math.c"
target triple = "x86_64-unknown-linux-gnu"

define i32 @delta(i32 %a, i32 %b) !dbg !1 {
entry:
  %x = sub i32 %a, %b, !dbg !5
  %y = mul i32 %x, 9, !dbg !6
  ret i32 %y, !dbg !7
}

!llvm.dbg.cu = !{!0}
!0 = distinct !DICompileUnit(language: DW_LANG_C99, file: !2, producer: "Aro", isOptimized: false, runtimeVersion: 0, emissionKind: FullDebug)
!1 = distinct !DISubprogram(name: "delta", scope: !2, file: !2, line: 3, type: !3, scopeLine: 3, spFlags: DISPFlagDefinition, unit: !0)
!2 = !DIFile(filename: "math.c", directory: "/src")
!3 = !DISubroutineType(types: !4)
!4 = !{!8, !8, !8}
!5 = !DILocation(line: 4, column: 9, scope: !1)
!6 = !DILocation(line: 5, column: 9, scope: !1)
!7 = !DILocation(line: 6, column: 3, scope: !1)
!8 = !DIBasicType(name: "int", size: 32, encoding: DW_ATE_signed)
