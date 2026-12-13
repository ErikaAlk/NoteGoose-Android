cmake_minimum_required(VERSION 3.25)
project(GoogleInkWindow LANGUAGES CXX)
set(CMAKE_CXX_STANDARD 20)
add_compile_options(
  "-ffile-prefix-map=${INK_SOURCE}=ink"
  "-ffile-prefix-map=${ABSL_SOURCE}=abseil-cpp"
  "-ffile-prefix-map=${CMAKE_CURRENT_SOURCE_DIR}=GoogleInkWindow")
add_subdirectory("${ABSL_SOURCE}" absl EXCLUDE_FROM_ALL)
set(core "${INK_SOURCE}/ink")
add_library(ink-window STATIC "window.cc")
target_include_directories(ink-window PRIVATE "include")
target_sources(ink-window PRIVATE "${core}/geometry/affine_transform.cc" "${core}/geometry/quad.cc"
    "${core}/geometry/rect.cc" "${core}/geometry/segment.cc" "${core}/geometry/triangle.cc")
target_sources(ink-window PRIVATE
  "${core}/strokes/internal/stroke_input_modeler.cc"
  "${core}/strokes/internal/stroke_input_modeler/passthrough_input_modeler.cc"
  "${core}/strokes/internal/stroke_input_modeler/sliding_window_input_modeler.cc"
  "${core}/strokes/input/stroke_input.cc"
  "${core}/strokes/input/stroke_input_batch.cc"
  "${core}/strokes/input/internal/stroke_input_validation_helpers.cc"
  "${core}/geometry/angle.cc" "${core}/geometry/vec.cc"
  "${core}/geometry/internal/lerp.cc" "${core}/geometry/internal/modulo.cc" "${core}/geometry/point.cc"
  "${core}/types/duration.cc" "${core}/types/physical_distance.cc")
target_include_directories(ink-window PRIVATE "${INK_SOURCE}")
target_link_libraries(ink-window PRIVATE absl::check absl::statusor absl::status_builder absl::strings absl::str_format)
if(APPLE)
  target_link_options(ink-window PRIVATE -Wl,-dead_strip)
endif()
