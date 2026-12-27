#pragma once
#include <array>
#include <cmath>
// Fit unit-centered radial powers to (squared radius, gain minus one).
template <int N, class Sample> std::array<double, N> fitRadial(int count, Sample sample) {
    double a[N][N + 1] = {};
    for (int i = 1; i <= count; i++) {
        auto [x, y] = sample(i);
        for (int j = 0; j < N; j++) {
            for (int k = 0; k < N; k++)
                a[j][k] += std::pow(x, j + k + 2);
            a[j][N] += y * std::pow(x, j + 1);
        }
    }
    std::array<double, N> result{};
    for (int i = 0; i < N; i++) {
        double pivot = a[i][i];
        for (int k = i; k <= N; k++)
            a[i][k] /= pivot;
        for (int j = 0; j < N; j++)
            if (i != j) {
                double scale = a[j][i];
                for (int k = i; k <= N; k++)
                    a[j][k] -= scale * a[i][k];
            }
    }
    for (int i = 0; i < N; i++)
        result[i] = a[i][N];
    return result;
}
