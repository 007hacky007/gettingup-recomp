// Just enough PNG for the upscaler's input and output: 8-bit RGB, not
// interlaced (reading also takes gray and RGBA, dropping the alpha).
#pragma once
#include <cstdint>
#include <string>
#include <vector>

bool WritePng(const std::string& path, const uint8_t* rgb, uint32_t w, uint32_t h);
// RGB, 3 bytes a pixel; empty on any error.
std::vector<uint8_t> ReadPng(const std::string& path, uint32_t* w, uint32_t* h);
