// SPDX-License-Identifier: Apache-2.0
// ============================================================================
// spi_adc_model — testbench "ADC" on an SPI chip select (mode 0, MSB first).
// Every byte clocked while CS is low returns the next sample of a ramp:
// sample k = (START + k) mod 256, k counting from the moment the harness
// enables the model (`en` rising restarts the ramp). MOSI is ignored (the
// master sends dummy bytes to start a conversion). MISO changes on the
// falling SCK edge (and when CS falls), the master samples on the rising
// edge. Samples sent are counted in `count` for the harness.
// ============================================================================
`timescale 1ns/1ps
module spi_adc_model #(
    parameter logic [7:0] START = 8'h30
)(
    input  logic en,
    input  wire  cs_n,
    input  wire  sck,
    output wire  miso,
    output int   count
);
    logic [7:0] sample = START;
    int         nbits  = 0;
    logic       miso_q = 1'b1;
    initial count = 0;

    assign miso = (en && cs_n === 1'b0) ? miso_q : 1'bz;

    always @(posedge en) begin              // (CS may already be low)
        sample = START;
        nbits  = 0;
        count  = 0;
        miso_q = START[7];
    end
    always @(negedge cs_n) if (en) begin
        nbits  = 0;
        miso_q = sample[7];
    end
    always @(posedge sck) if (en && cs_n === 1'b0) begin
        nbits++;
        if (nbits == 8) begin               // byte done: next sample
            nbits  = 0;
            sample = sample + 8'd1;
            count++;
        end
    end
    always @(negedge sck) if (en && cs_n === 1'b0)
        miso_q = sample[7 - nbits];
endmodule
