/*
 * Alexander Christhian (AX)
 * CodeASM.S - Assembly code for 8x8 LED Matrix Snake
 * Target: Arduino Uno (ATmega328P)
 * 
 * Hardware connections :
 * - MAX7219 DIN  -> Arduino Pin 12 (PB4)
 * - MAX7219 CLK  -> Arduino Pin 10 (PB2)
 * - MAX7219 CS   -> Arduino Pin 11 (PB3)
 * - 8x8 LED Matrix -> MAX7219 output pins
 *
 * COORDINATE SYSTEM:
 * Row 0 = BOTTOM, Row 7 = TOP
 * Col 0 = LEFT, Col 7 = RIGHT
 * (0,0) = Bottom-left corner
 * (7,7) = Top-right corner
 */

#define __SFR_OFFSET 0x00
#include "avr/io.h"

.global main

; MAX7219 Register Addresses
.equ MAX7219_REG_NOOP,        0x00
.equ MAX7219_REG_DIGIT0,      0x01
.equ MAX7219_REG_DIGIT1,      0x02
.equ MAX7219_REG_DIGIT2,      0x03
.equ MAX7219_REG_DIGIT3,      0x04
.equ MAX7219_REG_DIGIT4,      0x05
.equ MAX7219_REG_DIGIT5,      0x06
.equ MAX7219_REG_DIGIT6,      0x07
.equ MAX7219_REG_DIGIT7,      0x08
.equ MAX7219_REG_DECODEMODE,  0x09
.equ MAX7219_REG_INTENSITY,   0x0A
.equ MAX7219_REG_SCANLIMIT,   0x0B
.equ MAX7219_REG_SHUTDOWN,    0x0C
.equ MAX7219_REG_DISPLAYTEST, 0x0F

; SPI Pin Definitions 
; LedControl(DIN_PIN=12, CLK_PIN=10, CS_PIN=11, numDevices=1)
.equ SPI_MOSI_PIN,  4    ; Pin 12 - PB4 - Data Pin (DIN)
.equ SPI_SCK_PIN,   2    ; Pin 10 - PB2 - Clock Pin (CLK)  
.equ SPI_SS_PIN,    3    ; Pin 11 - PB3 - Chip Select (CS)

; USART Baud Rate Calculation (9600 baud @ 16MHz)
; UBRR_VAL = (16000000 / (16 * 9600)) - 1 = 103.17 ≈ 103
.equ UBRR_VAL, 103

; I2C LCD Constants (from TesI2C.S)
.equ PCF8574_ADDR, 0x27    ; I2C address of PCF8574
.equ LCD_RS, 0             ; P0 = Register Select
.equ LCD_RW, 1             ; P1 = Read/Write (always 0)
.equ LCD_EN, 2             ; P2 = Enable
.equ LCD_BL, 3             ; P3 = Backlight
; P4-P7 = Data bits D4-D7

; LCD Commands
.equ LCD_CLEAR, 0x01
.equ LCD_HOME, 0x02
.equ LCD_ENTRY, 0x06
.equ LCD_DISPLAY_ON, 0x0C
.equ LCD_FUNCTION_4BIT, 0x28
.equ LCD_SET_CURSOR_LINE2, 0xC0  ; Set cursor to beginning of second line

; Snake game data structures
.lcomm snake_x, 64          ; snakeX[64] array
.lcomm snake_y, 64          ; snakeY[64] array  
.lcomm snake_length, 1      ; snakeLength variable
.lcomm snake_dir, 1         ; direction variable
.lcomm food_x, 1            ; foodX variable
.lcomm food_y, 1            ; foodY variable
.lcomm move_counter, 2      ; Movement timer (16-bit)

; Add debug counter to reduce output frequency
.lcomm debug_counter, 1     ; Counter for debug output
.lcomm game_score, 1        ; Current player score
.lcomm game_over_flag, 1    ; Game over state flag
.lcomm is_paused, 1         ; Pause state flag
.lcomm game_should_restart, 1 ; Flag for restart from ISR
.lcomm debounce_counter, 1  ; Simple debounce counter
.lcomm game_speed, 2        ; Current game speed (16-bit, starts at 700)
.lcomm last_move_time, 2    ; Timer for movement control (16-bit)
.lcomm last_interrupt_time, 2  ; Timer for interrupt debouncing (16-bit)
.lcomm system_millis, 4    ; System millisecond counter (32-bit)

; Direction constants 
.equ DIR_UP, 0
.equ DIR_RIGHT, 1  
.equ DIR_DOWN, 2
.equ DIR_LEFT, 3

; Button pin definitions (pull-down, HIGH when pressed)
.equ BTN_UP_PIN, 3          ; PD3
.equ BTN_DOWN_PIN, 4        ; PD4  
.equ BTN_LEFT_PIN, 5        ; PD5
.equ BTN_RIGHT_PIN, 6       ; PD6
.equ BTN_PAUSE_PIN, 2       ; PD2 (INT0 for interrupt)

.text


;========================
;         STARTUP
;========================
main:
    ; Initialize stack pointer
    LDI   R16, hi8(RAMEND)
    OUT   SPH, R16
    LDI   R16, lo8(RAMEND)
    OUT   SPL, R16
    
    ; CRITICAL: Initialize all game variables to zero immediately
    ; This prevents garbage values from causing incorrect behavior
    LDI   R16, 0
    STS   game_over_flag, R16      ; Ensure game_over_flag is 0
    STS   is_paused, R16           ; Ensure is_paused is 0
    STS   game_should_restart, R16 ; Ensure game_should_restart is 0
    STS   debounce_counter, R16    ; Ensure debounce_counter is 0
    STS   game_score, R16          ; Ensure game_score is 0
    STS   debug_counter, R16       ; Ensure debug_counter is 0
    
    ; Initialize USART for debugging
    RCALL USART_Init
    
    ; Send initialization message
    LDI   ZL, lo8(msg_init)
    LDI   ZH, hi8(msg_init)
    RCALL USART_Send_String
    
    ; Initialize Software SPI (like LedControl)
    RCALL Software_SPI_Init
    
    ; Initialize I2C for LCD communication
    RCALL I2C_Master_Init
    
    ; Initialize LCD display
    RCALL LCD_Initialize
    
    ; Initialize MAX7219 for snake game
    LDI   ZL, lo8(msg_manual_test)
    LDI   ZH, hi8(msg_manual_test)
    RCALL USART_Send_String
    
    ; 1. Wake up device (shutdown register = 0x0C, data = 0x01 for normal operation)
    LDI   R24, 0              ; addr = 0
    LDI   R25, 0x0C           ; Shutdown register 
    LDI   R26, 0x01           ; Normal operation
    RCALL LedControl_SpiTransfer
    
    ; 2. Set intensity (intensity register = 0x0A, data = 0x08 for medium)
    LDI   R24, 0              ; addr = 0
    LDI   R25, 0x0A           ; Intensity register
    LDI   R26, 0x08           ; Medium intensity  
    RCALL LedControl_SpiTransfer
    
    ; 3. Set scan limit to 7 (scan all 8 rows)
    LDI   R24, 0              ; addr = 0
    LDI   R25, 0x0B           ; Scan limit register
    LDI   R26, 0x07           ; Scan rows 0-7
    RCALL LedControl_SpiTransfer
    
    ; 4. Set decode mode to 0 (no decode)
    LDI   R24, 0              ; addr = 0
    LDI   R25, 0x09           ; Decode mode register
    LDI   R26, 0x00           ; No decode
    RCALL LedControl_SpiTransfer
    
    ; 5. Clear display and initialize status array
    RCALL MAX7219_Clear_Display
    
    ; Initialize button pins as inputs (pull-down, so just INPUT mode)
    ; PD3, PD4, PD5, PD6 default to INPUT mode, so no additional setup needed
    
    ; Initialize pause button interrupt (PD2/INT0)
    ; Set PD2 as input WITHOUT pullup (pull-down button as user confirmed)
    CBI   DDRD, BTN_PAUSE_PIN   ; PD2 as input
    CBI   PORTD, BTN_PAUSE_PIN  ; Disable pullup (for pull-down button)
    
    ; Debug: Show pin setup
    LDI   ZL, lo8(msg_pin_setup)
    LDI   ZH, hi8(msg_pin_setup)
    RCALL USART_Send_String
    
    ; Configure INT0 for RISING edge (button press with pull-down)
    LDI   R16, (1 << ISC01)|(1 << ISC00)  ; Set ISC01=1, ISC00=1 for rising edge
    STS   EICRA, R16            ; Store to External Interrupt Control Register A
    
    ; Debug: Show edge config
    LDI   ZL, lo8(msg_edge_config)
    LDI   ZH, hi8(msg_edge_config)
    RCALL USART_Send_String
    
    ; Re-enable interrupt for testing with minimal handler
    LDI   R16, (1 << INT0)      ; Enable INT0
    OUT   EIMSK, R16            ; Enable external interrupt
    
    ; Debug: Show interrupt enable
    LDI   ZL, lo8(msg_int_enable)
    LDI   ZH, hi8(msg_int_enable)
    RCALL USART_Send_String
    
    ; Enable global interrupts
    SEI
    
    ; Debug: Show interrupt setup complete
    LDI   ZL, lo8(msg_interrupt_setup_complete)
    LDI   ZH, hi8(msg_interrupt_setup_complete)
    RCALL USART_Send_String
    
    ; Initialize snake game
    LDI   ZL, lo8(msg_snake_start)
    LDI   ZH, hi8(msg_snake_start)
    RCALL USART_Send_String
    
    RCALL Snake_Setup_Game

main_loop:
    
    ; 1. Handle restart logic 
    LDS   R16, game_should_restart
    CPI   R16, 0
    BREQ  no_restart_needed
    
    RCALL Snake_Setup_Game  ; This clears gameShouldRestart inside
    
no_restart_needed:
    ; 2. Core game logic 
    ; if (!isPaused && !gameOver) { handleInput(); updateGame(); }
    
    ; Check both conditions: !isPaused AND !gameOver
    LDS   R16, is_paused
    CPI   R16, 0
    BRNE  skip_game_logic    ; If paused, skip game logic
    
    LDS   R16, game_over_flag  
    CPI   R16, 0
    BRNE  skip_game_logic    ; If game over, skip game logic
    
    ; Both conditions met: NOT paused AND NOT game over
    RCALL Snake_Handle_Input
    RCALL Snake_Update_Game
    RJMP  skip_game_logic_end
    
skip_game_logic:
    ; Game logic skipped (paused or game over)
    
skip_game_logic_end:
    ; 3. LCD Display handling

    ; Simple debug every 1000 loops to show pause state
    LDS   R16, debug_counter
    INC   R16
    STS   debug_counter, R16
    CPI   R16, 100        ; Every 100 loops (reduced frequency)
    BRNE  skip_pause_debug
    
    ; Reset counter
    LDI   R16, 0
    STS   debug_counter, R16
    
    ; Check button state (pull-down button - LOW=not pressed, HIGH=pressed)
    IN    R16, PIND
    SBRC  R16, BTN_PAUSE_PIN  ; Skip if button LOW (not pressed)
    RJMP  button_pressed_debug
    
    ; Button not pressed, show button state LOW
    LDI   ZL, lo8(msg_button_low)
    LDI   ZH, hi8(msg_button_low)
    RCALL USART_Send_String
    
    ; TEST: Check all PORTD pins to see which one changes
    LDI   ZL, lo8(msg_portd_state)
    LDI   ZH, hi8(msg_portd_state)
    RCALL USART_Send_String
    
    ; Send PORTD value as simple decimal
    IN    R16, PIND
    MOV   R24, R16
    RCALL USART_Send_Byte
    
    LDI   R16, '\r'
    MOV   R24, R16
    RCALL USART_Send_Byte
    LDI   R16, '\n'
    MOV   R24, R16
    RCALL USART_Send_Byte
    
    RJMP  button_debug_done
    
button_pressed_debug:
    ; Button pressed, show button state HIGH (pull-down config)
    LDI   ZL, lo8(msg_button_high)
    LDI   ZH, hi8(msg_button_high)
    RCALL USART_Send_String
    
button_debug_done:
    
    ; Button not pressed, show pause state
    LDS   R16, is_paused
    CPI   R16, 0
    BREQ  debug_not_paused_simple
    
    ; Show paused state
    LDI   ZL, lo8(msg_debug_paused_simple)
    LDI   ZH, hi8(msg_debug_paused_simple)
    RCALL USART_Send_String
    RJMP  skip_pause_debug
    
debug_not_paused_simple:
    ; Show running state
    LDI   ZL, lo8(msg_debug_running_simple)
    LDI   ZH, hi8(msg_debug_running_simple)
    RCALL USART_Send_String
    RJMP  skip_pause_debug
    
skip_pause_debug:
    
    ; if (isPaused && !gameOver) { show "PAUSED" }
    LDS   R16, is_paused
    CPI   R16, 0
    BREQ  check_not_paused    ; If not paused, check if we need to clear
    
    LDS   R16, game_over_flag
    CPI   R16, 0  
    BRNE  check_game_over_display ; If game over, show game over message instead
    
    ; Show pause message (isPaused && !gameOver)
    LDI   R24, LCD_SET_CURSOR_LINE2
    ADD   R24, 4                ; Set cursor to line 2, column 5
    RCALL LCD_Command
    LDI   ZL, lo8(lcd_paused_string)
    LDI   ZH, hi8(lcd_paused_string)
    RCALL LCD_Display_String
    RJMP  main_loop_end
    
check_not_paused:
    ; if (!isPaused && !gameOver) { clear pause message }
    LDS   R16, game_over_flag
    CPI   R16, 0
    BRNE  check_game_over_display ; If game over, show game over message
    
    ; Clear pause message (!isPaused && !gameOver)
    LDI   R24, LCD_SET_CURSOR_LINE2 
    ADD   R24, 4                ; Set cursor to line 2, column 5
    RCALL LCD_Command
    LDI   ZL, lo8(lcd_spaces_string)
    LDI   ZH, hi8(lcd_spaces_string)
    RCALL LCD_Display_String
    RJMP  main_loop_end
    
check_game_over_display:
    ; if (gameOver) { show restart message }
    LDS   R16, game_over_flag
    CPI   R16, 0
    BREQ  main_loop_end
    
    ; Show game over restart message
    LDI   R24, LCD_SET_CURSOR_LINE2
    RCALL LCD_Command
    LDI   ZL, lo8(lcd_restart_string)
    LDI   ZH, hi8(lcd_restart_string)
    RCALL LCD_Display_String

main_loop_end:
    ; Decrement debounce counter if it's > 0
    LDS   R16, debounce_counter
    CPI   R16, 0
    BREQ  skip_debounce_decrement
    DEC   R16
    STS   debounce_counter, R16
    
skip_debounce_decrement:
    ; Small delay to prevent excessive CPU usage
    LDI   R20, 10
    RCALL Delay_ms
    
    RJMP  main_loop

;========================
;   INTERRUPT HANDLERS 
;========================
.global INT0_vect
INT0_vect:
    ; 1. Save all registers that will be modified by this ISR
    PUSH  R16
    PUSH  R17
    PUSH  R24
    PUSH  R25
    PUSH  ZL
    PUSH  ZH
    IN    R16, SREG         ; Save the Status Register
    PUSH  R16

    ; 2. Debounce Check: If debounce counter is not zero, ignore this press
    LDS   R16, debounce_counter
    CPI   R16, 0
    BRNE  isr_exit          ; If not zero, exit immediately

    ; 3. Set debounce counter to prevent re-entry (e.g., 50ms)
    LDI   R16, 50
    STS   debounce_counter, R16

    ; 4. Handle Game Over state first
    LDS   R16, game_over_flag
    CPI   R16, 0
    BRNE  isr_handle_restart ; If game is over, handle restart

    ; 5. If not game over, toggle pause state
    LDS   R16, is_paused
    LDI   R17, 1
    EOR   R16, R17          ; Toggle the pause flag (0->1, 1->0)
    STS   is_paused, R16
    RJMP  isr_exit

isr_handle_restart:
    ; Set the flag for the main loop to handle the restart
    LDI   R16, 1
    STS   game_should_restart, R16

isr_exit:
    ; 6. Restore all registers in reverse order
    POP   R16
    OUT   SREG, R16         ; Restore the Status Register
    POP   ZH
    POP   ZL
    POP   R25
    POP   R24
    POP   R17
    POP   R16
    RETI                    ; Return from interrupt

;========================
;   USART / Serial TX
;========================
USART_Init:
    ; Set baud rate registers
    LDI   R16, 0
    STS   UBRR0H, R16
    LDI   R16, UBRR_VAL
    STS   UBRR0L, R16
    ; Enable transmitter only
    LDI   R16, (1<<TXEN0)
    STS   UCSR0B, R16
    ; 8 data bits, no parity, 1 stop bit
    LDI   R16, (1<<UCSZ01)|(1<<UCSZ00)
    STS   UCSR0C, R16
    RET

USART_Send_Byte:
    ; Transmit byte in R24
    LDS   R17, UCSR0A
    SBRS  R17, UDRE0
    RJMP  USART_Send_Byte
    STS   UDR0, R24
    RET

; Send a zero-terminated string from program memory
; Input: Z register points to string in flash
USART_Send_String:
    LPM   R24, Z+         ; Load byte from program memory and increment Z
    CPI   R24, 0          ; Check if end of string
    BREQ  .Lstring_end    ; If zero, we're done
    RCALL USART_Send_Byte ; Send the character
    RJMP  USART_Send_String ; Continue with next character
.Lstring_end:
    RET

; Send a single digit (0-9) via USART
; Input: R24 = digit value (0-9)
USART_Send_Digit:
    PUSH  R25
    CPI   R24, 10             ; Check if >= 10
    BRSH  send_digit_exit     ; If >= 10, don't send
    SUBI  R24, -'0'           ; Convert to ASCII (subtract negative = add)
    RCALL USART_Send_Byte
send_digit_exit:
    POP   R25
    RET

; Send byte as hex for debugging
; Input: R16 = byte to send as hex
USART_Send_Byte_As_Hex:
    PUSH  R17
    PUSH  R18
    
    ; Send upper nibble
    MOV   R17, R16
    SWAP  R17
    ANDI  R17, 0x0F
    CPI   R17, 10
    BRLO  upper_digit
    SUBI  R17, -55         ; Convert to 'A'-'F'
    RJMP  send_upper
upper_digit:
    SUBI  R17, -48         ; Convert to '0'-'9'
send_upper:
    MOV   R24, R17
    RCALL USART_Send_Byte
    
    ; Send lower nibble
    MOV   R17, R16
    ANDI  R17, 0x0F
    CPI   R17, 10
    BRLO  lower_digit
    SUBI  R17, -55         ; Convert to 'A'-'F'
    RJMP  send_lower
lower_digit:
    SUBI  R17, -48         ; Convert to '0'-'9'
send_lower:
    MOV   R24, R17
    RCALL USART_Send_Byte
    
    POP   R18
    POP   R17
    RET

;========================================================================================
; I2C MASTER FUNCTIONS (from TesI2C.S)
;========================================================================================
I2C_Master_Init:
    ; Configure SDA/SCL pins (PC4/PC5) as inputs with pullups
    CBI   DDRC, 4          ; SDA as input
    CBI   DDRC, 5          ; SCL as input
    SBI   PORTC, 4         ; Enable SDA pullup
    SBI   PORTC, 5         ; Enable SCL pullup
    
    ; Set I2C clock rate to 100kHz (TWBR = 72 for 16MHz)
    LDI   R16, 72
    STS   TWBR, R16
    
    ; Clear prescaler bits
    LDI   R16, 0
    STS   TWSR, R16
    
    ; Enable TWI
    LDI   R16, (1<<TWEN)
    STS   TWCR, R16
    RET

; Send START condition
I2C_Start:
    LDI   R16, (1<<TWINT)|(1<<TWSTA)|(1<<TWEN)
    STS   TWCR, R16
    RCALL I2C_Wait_Complete
    RET

; Send STOP condition  
I2C_Stop:
    LDI   R16, (1<<TWINT)|(1<<TWSTO)|(1<<TWEN)
    STS   TWCR, R16
    RET

; Write byte to I2C bus
; Input: R24 = byte to send
I2C_Write:
    STS   TWDR, R24
    LDI   R16, (1<<TWINT)|(1<<TWEN)
    STS   TWCR, R16
    RCALL I2C_Wait_Complete
    RET

; Wait for I2C operation to complete
I2C_Wait_Complete:
    LDS   R16, TWCR
    SBRS  R16, TWINT
    RJMP  I2C_Wait_Complete
    RET

; Send byte to PCF8574
; Input: R24 = data byte
PCF8574_Send:
    PUSH  R25
    MOV   R25, R24         ; Save data
    
    RCALL I2C_Start
    
    ; Send PCF8574 address + write bit
    LDI   R24, (PCF8574_ADDR << 1)
    RCALL I2C_Write
    
    ; Send data byte
    MOV   R24, R25
    RCALL I2C_Write
    
    RCALL I2C_Stop
    
    POP   R25
    RET

;========================================================================================
; LCD FUNCTIONS - HD44780 via PCF8574 (from TesI2C.S)
;========================================================================================

; Send 4-bit nibble to LCD
; Input: R24 = nibble (upper 4 bits), R25 = RS flag (0=cmd, 1=data)
LCD_Send_Nibble:
    PUSH  R26
    
    ; Build PCF8574 byte: [D7 D6 D5 D4 BL EN RW RS]
    MOV   R26, R24         ; Get nibble
    ANDI  R26, 0xF0        ; Keep only upper 4 bits
    ORI   R26, (1<<LCD_BL) ; Always keep backlight on
    
    ; Add RS bit if needed
    CPI   R25, 0
    BREQ  .no_rs_nibble
    ORI   R26, (1<<LCD_RS)
.no_rs_nibble:
    
    ; Send with EN=0
    MOV   R24, R26
    RCALL PCF8574_Send
    RCALL Delay_LCD_Microseconds
    
    ; Send with EN=1 (pulse enable high)
    ORI   R26, (1<<LCD_EN)
    MOV   R24, R26
    RCALL PCF8574_Send
    RCALL Delay_LCD_Microseconds
    
    ; Send with EN=0 (complete enable pulse)
    ANDI  R26, ~(1<<LCD_EN)
    MOV   R24, R26
    RCALL PCF8574_Send
    RCALL Delay_LCD_Microseconds
    
    POP   R26
    RET

; Send complete byte to LCD (splits into two nibbles)
; Input: R24 = byte, R25 = RS flag
LCD_Send_Byte:
    PUSH  R26
    MOV   R26, R24         ; Save byte
    
    ; Send upper nibble
    ANDI  R24, 0xF0
    RCALL LCD_Send_Nibble
    
    ; Send lower nibble
    MOV   R24, R26
    SWAP  R24              ; Move lower nibble to upper position
    ANDI  R24, 0xF0
    RCALL LCD_Send_Nibble
    
    ; Command delay
    RCALL Delay_LCD_Milliseconds
    
    POP   R26
    RET

; Send command to LCD
LCD_Command:
    LDI   R25, 0           ; RS=0 for commands
    RCALL LCD_Send_Byte
    RET

; Send data to LCD  
LCD_Data:
    LDI   R25, 1           ; RS=1 for data
    RCALL LCD_Send_Byte
    RET

; Complete LCD initialization sequence
LCD_Initialize:
    ; Wait for LCD power-up
    RCALL Delay_LCD_50_Milliseconds
    
    ; Send reset sequence (8-bit mode initialization)
    LDI   R24, 0x30        ; Function set: 8-bit
    LDI   R25, 0           ; Command mode
    RCALL LCD_Send_Nibble
    RCALL Delay_LCD_5_Milliseconds
    
    ; Second reset
    LDI   R24, 0x30
    LDI   R25, 0
    RCALL LCD_Send_Nibble
    RCALL Delay_LCD_Milliseconds
    
    ; Third reset
    LDI   R24, 0x30
    LDI   R25, 0
    RCALL LCD_Send_Nibble
    RCALL Delay_LCD_Milliseconds
    
    ; Switch to 4-bit mode
    LDI   R24, 0x20        ; Function set: 4-bit
    LDI   R25, 0
    RCALL LCD_Send_Nibble
    RCALL Delay_LCD_Milliseconds
    
    ; Now we're in 4-bit mode, send full commands
    
    ; Function set: 4-bit, 2 lines, 5x8 font
    LDI   R24, LCD_FUNCTION_4BIT
    RCALL LCD_Command
    
    ; Display control: display on, cursor off, blink off
    LDI   R24, LCD_DISPLAY_ON
    RCALL LCD_Command
    
    ; Clear display
    LDI   R24, LCD_CLEAR
    RCALL LCD_Command
    RCALL Delay_LCD_5_Milliseconds  ; Clear needs extra time
    
    ; Entry mode: increment cursor, no shift
    LDI   R24, LCD_ENTRY
    RCALL LCD_Command
    
    RET

; Display string from program memory on LCD
; Input: Z register (R31:R30) = pointer to string in program memory
LCD_Display_String:
    PUSH  R28              ; Save Y register low
    PUSH  R29              ; Save Y register high
    PUSH  R24              ; Save R24
    
.lcd_display_char_loop:
    ; Read character from program memory
    LPM   R24, Z+          ; Load character and increment Z
    
    ; Check if we've reached the null terminator
    CPI   R24, 0
    BREQ  .lcd_display_complete
    
    ; Send character to LCD
    RCALL LCD_Data
    
    ; Continue with next character
    RJMP  .lcd_display_char_loop
    
.lcd_display_complete:
    POP   R24              ; Restore R24
    POP   R29              ; Restore Y register high
    POP   R28              ; Restore Y register low
    RET

; LCD-specific delay functions
Delay_LCD_Microseconds:
    PUSH  R16
    LDI   R16, 16          ; ~1μs at 16MHz
.delay_lcd_us:
    NOP
    DEC   R16
    BRNE  .delay_lcd_us
    POP   R16
    RET

Delay_LCD_Milliseconds:
    PUSH  R17
    LDI   R17, 250         ; ~1ms
.delay_lcd_ms:
    RCALL Delay_LCD_Microseconds
    DEC   R17
    BRNE  .delay_lcd_ms
    POP   R17
    RET

Delay_LCD_5_Milliseconds:
    PUSH  R18
    LDI   R18, 5
.delay_lcd_5ms:
    RCALL Delay_LCD_Milliseconds
    DEC   R18
    BRNE  .delay_lcd_5ms
    POP   R18
    RET

Delay_LCD_50_Milliseconds:
    PUSH  R18
    LDI   R18, 50
.delay_lcd_50ms:
    RCALL Delay_LCD_Milliseconds
    DEC   R18
    BRNE  .delay_lcd_50ms
    POP   R18
    RET


;========================
;   Software SPI (bit-banging) like LedControl
;========================
Software_SPI_Init:
    ; Set MOSI, CLK, CS as outputs (like LedControl pinMode)
    LDI   R16, (1<<SPI_MOSI_PIN)|(1<<SPI_SCK_PIN)|(1<<SPI_SS_PIN)
    OUT   DDRB, R16
    
    ; Set CS high initially (like LedControl digitalWrite)
    SBI   PORTB, SPI_SS_PIN
    RET

; Software implementation of Arduino's shiftOut(MSBFIRST)
; Input: R16 = data byte to shift out
Software_ShiftOut:
    PUSH  R17
    PUSH  R18
    
    LDI   R17, 8              ; 8 bits to shift
    MOV   R18, R16            ; Copy data
    
shift_loop:
    ; Check MSB (bit 7)
    SBRC  R18, 7              ; Skip if bit 7 is clear
    SBI   PORTB, SPI_MOSI_PIN ; Set MOSI high
    SBRS  R18, 7              ; Skip if bit 7 is set  
    CBI   PORTB, SPI_MOSI_PIN ; Set MOSI low
    
    ; Clock pulse
    SBI   PORTB, SPI_SCK_PIN  ; Clock high
    NOP                       ; Small delay
    NOP
    CBI   PORTB, SPI_SCK_PIN  ; Clock low
    NOP                       ; Small delay
    NOP
    
    LSL   R18                 ; Shift left for next bit
    DEC   R17                 ; Decrement bit counter
    BRNE  shift_loop          ; Continue if more bits
    
    POP   R18
    POP   R17
    RET

;========================
;   MAX7219 Control Functions
;========================
; LedControl-style SPI transfer using software bit-banging
; Input: R24 = address, R25 = opcode, R26 = data

LedControl_SpiTransfer:
    PUSH  R20
    PUSH  R21
    
    ; For single device, we send 2 bytes: opcode first, then data
    ; CS low to start transmission
    CBI   PORTB, SPI_SS_PIN
    
    ; Send opcode first (like LedControl: spidata[offset+1]=opcode)
    MOV   R16, R25
    RCALL Software_ShiftOut
    
    ; Send data second (like LedControl: spidata[offset]=data)
    MOV   R16, R26  
    RCALL Software_ShiftOut
    
    ; CS high to end transmission
    SBI   PORTB, SPI_SS_PIN
    
    ; Small delay for command processing
    LDI   R20, 10
transfer_delay:
    RCALL Delay_us
    DEC   R20
    BRNE  transfer_delay
    
    POP   R21
    POP   R20
    RET

MAX7219_Clear_Display:
    ; Clear all 8 rows by writing 0x00 to each digit register
    LDI   R20, 8              ; Counter for 8 rows
    LDI   R21, 1              ; Row counter (1-8, register addresses)
    
clear_loop:
    ; Send clear command to device - use register address (1-8)
    LDI   R24, 0              ; addr = 0 (single device)
    MOV   R25, R21            ; register address (1-8)
    LDI   R26, 0x00           ; data = 0 (clear)
    RCALL LedControl_SpiTransfer
    
    INC   R21                 ; Next register
    DEC   R20                 ; Decrement counter
    BRNE  clear_loop          ; Continue if not zero
    
    RET

;========================
;     Delay Functions
;========================
Delay_ms:
    ; Accurate ~1 ms delay at 16 MHz
    PUSH  R22
    PUSH  R23
    LDI   R22, 16             ; 16 cycles for 1ms at 16MHz
.Ldelay_outer:
    LDI   R23, 250            ; Inner loop
.Ldelay_inner:
    NOP                       ; 1 cycle
    NOP                       ; 1 cycle  
    NOP                       ; 1 cycle
    DEC   R23                 ; 1 cycle
    BRNE  .Ldelay_inner       ; 2/1 cycles
    DEC   R22
    BRNE  .Ldelay_outer
    POP   R23
    POP   R22
    RET

; Delay in microseconds (approximate)
Delay_us:
    PUSH  R22
    LDI   R22, 4              ; Approximate microsecond delay
.Ldelay_us:
    NOP
    DEC   R22
    BRNE  .Ldelay_us
    POP   R22
    RET

;========================
;     SNAKE GAME FUNCTIONS
;========================

; Initialize snake game 
Snake_Setup_Game:
    PUSH  R16
    PUSH  R17
    PUSH  XL
    PUSH  XH

    ; Initialize game variables
    ; score = 0;
    LDI   R16, 0
    LDI   R17, 1
    STS   game_score, R16
    
    ; gameOver = false;
    STS   game_over_flag, R16
    
    ; isPaused = false;
    STS   is_paused, R16
    
    ; gameShouldRestart = false;
    STS   game_should_restart, R16
    
    ; debounce_counter = 0;
    STS   debounce_counter, R16
    
    ; direction = DIR_RIGHT;
    LDI   R16, DIR_RIGHT
    STS   snake_dir, R16
    
    ; snakeLength = 3;
    LDI   R16, 3
    STS   snake_length, R16
    
    ; gameSpeed = 50; (reasonable speed for counter-based timing)
    LDI   R16, lo8(50)
    STS   game_speed, R16
    LDI   R16, hi8(50)
    STS   game_speed+1, R16
    
    ; Initialize snake position: snakeX[0] = 3; snakeY[0] = 4;
    LDI   XL, lo8(snake_x)
    LDI   XH, hi8(snake_x)
    LDI   R16, 3
    ST    X+, R16          ; snakeX[0] = 3
    LDI   R16, 2           
    ST    X+, R16          ; snakeX[1] = 2
    LDI   R16, 1
    ST    X, R16           ; snakeX[2] = 1
    
    ; snakeY[0] = 4; snakeY[1] = 4; snakeY[2] = 4;
    LDI   XL, lo8(snake_y)
    LDI   XH, hi8(snake_y)
    LDI   R16, 4
    ST    X+, R16          ; snakeY[0] = 4
    ST    X+, R16          ; snakeY[1] = 4
    ST    X, R16           ; snakeY[2] = 4
    
    ; Reset movement counter
    LDI   R16, 0
    STS   move_counter, R16
    STS   move_counter+1, R16
    STS   last_move_time, R16
    STS   last_move_time+1, R16
    
    ; Generate initial food (proper random generation)
    RCALL Snake_Generate_Food_Random
    
    ; Update LCD display with score
    RCALL Snake_Update_LCD
    
    ; Send debug message
    LDI   ZL, lo8(msg_snake_init)
    LDI   ZH, hi8(msg_snake_init)
    RCALL USART_Send_String
    
    ; Draw initial game board using simple method
    RCALL Snake_Draw_Game_Board_Simple
    
    POP   XH
    POP   XL
    POP   R17
    POP   R16
    RET

; Handle button input 
Snake_Handle_Input:
    PUSH  R16
    PUSH  R17
    
    ; Read current direction
    LDS   R17, snake_dir
    
    ; Check UP button (PD3) - HIGH when pressed, can't reverse to DOWN
    IN    R16, PIND
    SBRC  R16, BTN_UP_PIN     ; Skip if button NOT pressed
    RJMP  check_up_valid
    RJMP  check_down
    
check_up_valid:
    CPI   R17, DIR_DOWN       ; Check if current direction is DOWN
    BREQ  check_down          ; If DOWN, can't go UP (anti-reverse)
    LDI   R16, DIR_UP
    STS   snake_dir, R16
    LDI   ZL, lo8(msg_btn_up)
    LDI   ZH, hi8(msg_btn_up)
    RCALL USART_Send_String
    RJMP  input_done
    
check_down:
    ; Check DOWN button (PD4) - HIGH when pressed, can't reverse to UP
    IN    R16, PIND
    SBRC  R16, BTN_DOWN_PIN   ; Skip if button NOT pressed
    RJMP  check_down_valid
    RJMP  check_left
    
check_down_valid:
    CPI   R17, DIR_UP         ; Check if current direction is UP
    BREQ  check_left          ; If UP, can't go DOWN (anti-reverse)
    LDI   R16, DIR_DOWN
    STS   snake_dir, R16
    LDI   ZL, lo8(msg_btn_down)
    LDI   ZH, hi8(msg_btn_down)
    RCALL USART_Send_String
    RJMP  input_done

check_left:
    ; Check LEFT button (PD5) - HIGH when pressed, can't reverse to RIGHT
    IN    R16, PIND
    SBRC  R16, BTN_LEFT_PIN   ; Skip if button NOT pressed
    RJMP  check_left_valid
    RJMP  check_right
    
check_left_valid:
    CPI   R17, DIR_RIGHT      ; Check if current direction is RIGHT
    BREQ  check_right         ; If RIGHT, can't go LEFT (anti-reverse)
    LDI   R16, DIR_LEFT
    STS   snake_dir, R16
    LDI   ZL, lo8(msg_btn_left)
    LDI   ZH, hi8(msg_btn_left)
    RCALL USART_Send_String
    RJMP  input_done

check_right:
    ; Check RIGHT button (PD6) - HIGH when pressed, can't reverse to LEFT
    IN    R16, PIND
    SBRC  R16, BTN_RIGHT_PIN  ; Skip if button NOT pressed
    RJMP  check_right_valid
    RJMP  input_done
    
check_right_valid:
    CPI   R17, DIR_LEFT       ; Check if current direction is LEFT
    BREQ  input_done          ; If LEFT, can't go RIGHT (anti-reverse)
    LDI   R16, DIR_RIGHT
    STS   snake_dir, R16
    LDI   ZL, lo8(msg_btn_right)
    LDI   ZH, hi8(msg_btn_right)
    RCALL USART_Send_String

input_done:
    POP   R17
    POP   R16
    RET

; Update game logic with movement timer 
Snake_Update_Game:
    PUSH  R16
    PUSH  R17
    PUSH  R18
    PUSH  R19
    PUSH  R20
    PUSH  R21
    PUSH  XL
    PUSH  XH
    PUSH  YL
    PUSH  YH
    
    ; Check if enough time has passed 
    LDS   R16, move_counter
    LDS   R17, move_counter+1
    LDS   R18, game_speed      ; Load current game speed
    LDS   R19, game_speed+1
    
    ; Increment movement counter
    SUBI  R16, -1             ; Add 1 to low byte
    SBCI  R17, -1             ; Add carry to high byte
    STS   move_counter, R16
    STS   move_counter+1, R17
    
    ; Compare counter with game speed
    CP    R16, R18            ; Compare low bytes
    CPC   R17, R19            ; Compare high bytes with carry
    BRSH  continue_movement   ; If counter >= game_speed, continue movement
    RJMP  update_done         ; Else jump to end (long jump)
    
continue_movement:
    ; Reset movement counter
    LDI   R16, 0
    STS   move_counter, R16
    STS   move_counter+1, R16
    
    ; Send movement message
    LDI   ZL, lo8(msg_snake_moved)
    LDI   ZH, hi8(msg_snake_moved)
    RCALL USART_Send_String
    
    ; Calculate next head position based on direction
    ; Get current head position (snakeX[0], snakeY[0])
    LDI   XL, lo8(snake_x)
    LDI   XH, hi8(snake_x)
    LD    R18, X              ; R18 = nextX = snakeX[0]
    
    LDI   XL, lo8(snake_y)
    LDI   XH, hi8(snake_y)
    LD    R19, X              ; R19 = nextY = snakeY[0]
    
    ; Apply direction to calculate next position
    LDS   R16, snake_dir
    CPI   R16, DIR_UP
    BRNE  check_down_move
    INC   R19                 ; nextY++ for UP
    RJMP  check_wrap
    
check_down_move:
    CPI   R16, DIR_DOWN
    BRNE  check_left_move
    DEC   R19                 ; nextY-- for DOWN
    RJMP  check_wrap
    
check_left_move:
    CPI   R16, DIR_LEFT
    BRNE  check_right_move
    DEC   R18                 ; nextX-- for LEFT
    RJMP  check_wrap
    
check_right_move:
    INC   R18                 ; nextX++ for RIGHT (default)
    
check_wrap:
    ; Wrap around screen logic 
    ; In assembly, unsigned values wrap: 0-1 = 255, so check for 255 (0xFF) = "negative"
    
    ; Debug: Show values before wrapping
    LDI   ZL, lo8(msg_debug_before_wrap)
    LDI   ZH, hi8(msg_debug_before_wrap)
    RCALL USART_Send_String
    MOV   R24, R18            ; Send X coordinate
    RCALL USART_Send_Digit
    LDI   ZL, lo8(msg_debug_comma)
    LDI   ZH, hi8(msg_debug_comma)
    RCALL USART_Send_String
    MOV   R24, R19            ; Send Y coordinate
    RCALL USART_Send_Digit
    LDI   ZL, lo8(msg_debug_close)
    LDI   ZH, hi8(msg_debug_close)
    RCALL USART_Send_String
    
    ; if (nextX < 0) nextX = 7;  -> if (nextX == 255) nextX = 7;
    CPI   R18, 255            ; Check if nextX wrapped to 255 (was -1)
    BRNE  check_x_high        ; If not 255, check high bound
    LDI   R18, 7              ; Wrap to right edge
    LDI   ZL, lo8(msg_debug_wrap_left)
    LDI   ZH, hi8(msg_debug_wrap_left)
    RCALL USART_Send_String
    RJMP  check_y_low         ; Skip high check since we just set it
    
check_x_high:
    ; if (nextX >= 8) nextX = 0;
    CPI   R18, 8
    BRLO  check_y_low         ; Branch if R18 < 8
    LDI   R18, 0              ; Wrap to left edge
    LDI   ZL, lo8(msg_debug_wrap_right)
    LDI   ZH, hi8(msg_debug_wrap_right)
    RCALL USART_Send_String
    
check_y_low:
    ; if (nextY < 0) nextY = 7;  -> if (nextY == 255) nextY = 7;
    CPI   R19, 255            ; Check if nextY wrapped to 255 (was -1)
    BRNE  check_y_high        ; If not 255, check high bound
    LDI   R19, 7              ; Wrap to bottom edge
    LDI   ZL, lo8(msg_debug_wrap_up)
    LDI   ZH, hi8(msg_debug_wrap_up)
    RCALL USART_Send_String
    RJMP  no_collision        ; Skip high check since we just set it
    
check_y_high:
    ; if (nextY >= 8) nextY = 0;
    CPI   R19, 8
    BRLO  collision_check_before_shift  ; Branch if R19 < 8, go to collision check
    LDI   R19, 0              ; Wrap to top edge
    LDI   ZL, lo8(msg_debug_wrap_down)
    LDI   ZH, hi8(msg_debug_wrap_down)
    RCALL USART_Send_String
    
collision_check_before_shift:
    ; Check for body collision BEFORE shifting body 
    ; for (int i = 0; i < snakeLength; i++) {
    ;   if (nextX == snakeX[i] && nextY == snakeY[i]) { gameOver = true; break; }
    ; }
    LDS   R20, snake_length   ; R20 = loop limit  
    LDI   R21, 0              ; R21 = index i (START FROM 0!)
    
collision_check_loop:
    CP    R21, R20            ; Compare i with snakeLength
    BRSH  no_collision        ; If i >= snakeLength, no collision
    
    ; Get snakeX[i]
    LDI   XL, lo8(snake_x)
    LDI   XH, hi8(snake_x)
    ADD   XL, R21
    LDI   R16, 0
    ADC   XH, R16
    LD    R16, X              ; R16 = snakeX[i]
    
    ; Get snakeY[i]  
    LDI   XL, lo8(snake_y)
    LDI   XH, hi8(snake_y)
    ADD   XL, R21
    LDI   R17, 0
    ADC   XH, R17
    LD    R17, X              ; R17 = snakeY[i]
    
    ; Check if nextX == snakeX[i] && nextY == snakeY[i] (BEFORE body shifting)
    CP    R18, R16            ; Compare nextX with snakeX[i]
    BRNE  collision_continue  ; If not equal, continue
    CP    R19, R17            ; Compare nextY with snakeY[i]
    BRNE  collision_continue  ; If not equal, continue
    
    ; Collision detected with body segment! Set game over
    LDI   ZL, lo8(msg_debug_collision)
    LDI   ZH, hi8(msg_debug_collision)
    RCALL USART_Send_String
    
    ; Set game over flag
    LDI   R16, 1
    STS   game_over_flag, R16
    
    ; Show game over screen on LCD
    RCALL Snake_Show_Game_Over_Screen
    RJMP  update_done
    
collision_continue:
    INC   R21                 ; i++
    RJMP  collision_check_loop
    
no_collision:
    ; Check if snake ate food 
    ; if (nextX == foodX && nextY == foodY)
    LDS   R16, food_x         ; R16 = foodX
    LDS   R17, food_y         ; R17 = foodY
    
    CP    R18, R16            ; Compare nextX with foodX
    BRNE  no_food_eaten       ; If not equal, no food eaten
    CP    R19, R17            ; Compare nextY with foodY
    BRNE  no_food_eaten       ; If not equal, no food eaten
    
    ; Food eaten! Increment score and snake length (removed speed increase)
    LDS   R16, game_score
    INC   R16
    STS   game_score, R16     ; score++
    
    LDS   R16, snake_length
    INC   R16
    STS   snake_length, R16   ; snakeLength++
    
    ; Update LCD with new score
    RCALL Snake_Update_LCD
    
    ; Generate new food
    RCALL Snake_Generate_Food_Random
    
    ; Send food eaten message
    LDI   ZL, lo8(msg_food_eaten)
    LDI   ZH, hi8(msg_food_eaten)
    RCALL USART_Send_String
    
no_food_eaten:
    ; ALWAYS shift snake body :
    ; for (int i = snakeLength - 1; i > 0; i--) {
    ;   snakeX[i] = snakeX[i-1];
    ;   snakeY[i] = snakeY[i-1];
    ; }
    
    LDS   R20, snake_length   ; R20 = snakeLength (possibly incremented if food eaten)
    
    ; Start from snakeLength - 1 and work backwards
    ; for (int i = snakeLength - 1; i > 0; i--)
    MOV   R21, R20            ; R21 = i = snakeLength
    DEC   R21                 ; i = snakeLength - 1
    
shift_body_loop:
    CPI   R21, 0              ; Check if i > 0
    BREQ  shift_body_done     ; If i == 0, exit loop
    
    ; snakeX[i] = snakeX[i-1]
    MOV   R22, R21            ; R22 = i
    DEC   R22                 ; R22 = i-1
    
    ; Get snakeX[i-1]
    LDI   XL, lo8(snake_x)
    LDI   XH, hi8(snake_x)
    ADD   XL, R22
    LDI   R16, 0
    ADC   XH, R16
    LD    R16, X              ; R16 = snakeX[i-1]
    
    ; Set snakeX[i] = snakeX[i-1]
    LDI   XL, lo8(snake_x)
    LDI   XH, hi8(snake_x)
    ADD   XL, R21
    LDI   R17, 0
    ADC   XH, R17
    ST    X, R16              ; snakeX[i] = R16
    
    ; snakeY[i] = snakeY[i-1]
    ; Get snakeY[i-1]
    LDI   XL, lo8(snake_y)
    LDI   XH, hi8(snake_y)
    ADD   XL, R22
    LDI   R16, 0
    ADC   XH, R16
    LD    R16, X              ; R16 = snakeY[i-1]
    
    ; Set snakeY[i] = snakeY[i-1]
    LDI   XL, lo8(snake_y)
    LDI   XH, hi8(snake_y)
    ADD   XL, R21
    LDI   R17, 0
    ADC   XH, R17
    ST    X, R16              ; snakeY[i] = R16
    
    DEC   R21                 ; i--
    RJMP  shift_body_loop
    
shift_body_done:
    
update_head_position:
    ; Update head position :
    ; snakeX[0] = nextX;
    ; snakeY[0] = nextY;
    
    LDI   XL, lo8(snake_x)
    LDI   XH, hi8(snake_x)
    ST    X, R18              ; snakeX[0] = nextX
    
    LDI   XL, lo8(snake_y)
    LDI   XH, hi8(snake_y)
    ST    X, R19              ; snakeY[0] = nextY
    
    ; Debug: Show new head position
    LDI   ZL, lo8(msg_debug_pos)
    LDI   ZH, hi8(msg_debug_pos)
    RCALL USART_Send_String
    MOV   R24, R18            ; Send X coordinate
    RCALL USART_Send_Digit
    LDI   ZL, lo8(msg_debug_comma)
    LDI   ZH, hi8(msg_debug_comma)
    RCALL USART_Send_String
    MOV   R24, R19            ; Send Y coordinate
    RCALL USART_Send_Digit
    LDI   ZL, lo8(msg_debug_close)
    LDI   ZH, hi8(msg_debug_close)
    RCALL USART_Send_String
    
    ; Redraw the game board using simple method
    RCALL Snake_Draw_Game_Board_Simple

update_done:
    POP   YH
    POP   YL
    POP   XH
    POP   XL
    POP   R21
    POP   R20
    POP   R19
    POP   R18
    POP   R17
    POP   R16
    RET

; Generate proper random food position (avoiding snake body)
Snake_Generate_Food_Random:
    PUSH  R16
    PUSH  R17
    PUSH  R18
    PUSH  R19
    PUSH  R20
    PUSH  R21
    PUSH  XL
    PUSH  XH
    
    ; Use a more sophisticated pseudo-random generation
    ; Combining multiple sources for better randomness
generate_food_loop:
    ; Create pseudo-random seeds using multiple counters and memory
    LDS   R16, move_counter      ; Low byte seed
    LDS   R17, move_counter+1    ; High byte seed
    LDS   R18, game_score        ; Score as additional entropy
    LDS   R19, snake_length      ; Snake length as entropy
    
    ; Simple Linear Congruential Generator (LCG) for better distribution
    ; nextRand = (a * seed + c) mod m
    ; Using a=7, c=5 for simplicity
    MOV   R20, R16               ; Copy seed
    LDI   R21, 7                 ; Multiplier
    MUL   R20, R21               ; R1:R0 = seed * 7
    MOV   R20, R0                ; Get low byte result
    SUBI  R20, -5                ; Add 5 (subtract -5)
    ADD   R20, R17               ; Add high byte for more entropy
    ADD   R20, R18               ; Add score
    ADD   R20, R19               ; Add snake length
    
    ; Generate X coordinate (0-7) using better distribution
    MOV   R18, R20
    ANDI  R18, 0x07              ; Mask to get 0-7
    
    ; Generate Y coordinate (0-7) using different bits
    MOV   R21, R20
    SWAP  R21                    ; Swap nibbles for different bits
    ADD   R21, R17               ; Add more entropy
    ANDI  R21, 0x07              ; Mask to get 0-7
    MOV   R19, R21
    
    ; Alternative: if both coordinates are 0, force different values
    CPI   R18, 0
    BRNE  check_food_conflicts
    CPI   R19, 0
    BRNE  check_food_conflicts
    ; Both are 0, change to (3,3) for better visibility
    LDI   R18, 3
    LDI   R19, 3
    
check_food_conflicts:
    ; Check if food position conflicts with snake body
    ; do { ... } while (foodOnSnake);
    LDS   R20, snake_length      ; R20 = snake length
    LDI   R21, 0                 ; R21 = index
    
check_food_snake_conflict:
    CP    R21, R20               ; Compare index with length
    BRSH  food_position_ok       ; If >= length, position is OK
    
    ; Get snakeX[i]
    LDI   XL, lo8(snake_x)
    LDI   XH, hi8(snake_x)
    ADD   XL, R21
    LDI   R16, 0
    ADC   XH, R16
    LD    R16, X                 ; R16 = snakeX[i]
    
    ; Get snakeY[i]
    LDI   XL, lo8(snake_y)
    LDI   XH, hi8(snake_y)
    ADD   XL, R21
    LDI   R17, 0
    ADC   XH, R17
    LD    R17, X                 ; R17 = snakeY[i]
    
    ; Check if food position conflicts
    CP    R18, R16               ; Compare foodX with snakeX[i]
    BRNE  check_food_continue    ; If not equal, continue
    CP    R19, R17               ; Compare foodY with snakeY[i]
    BRNE  check_food_continue    ; If not equal, continue
    
    ; Conflict found! Try new position (like TesPakeIno.ino)
    ; Increment the random seed and try again
    LDS   R16, move_counter
    LDS   R17, move_counter+1
    INC   R16                    ; Increment for different result
    STS   move_counter, R16
    SBCI  R17, -1                ; Add carry
    STS   move_counter+1, R17
    RJMP  generate_food_loop     ; Generate new position
    
check_food_continue:
    INC   R21                    ; Next snake segment
    RJMP  check_food_snake_conflict
    
food_position_ok:
    ; Store final food position
    STS   food_x, R18
    STS   food_y, R19
    
    ; Debug message
    LDI   ZL, lo8(msg_food_generated)
    LDI   ZH, hi8(msg_food_generated)
    RCALL USART_Send_String
    MOV   R24, R18               ; Send X coordinate
    RCALL USART_Send_Digit
    LDI   ZL, lo8(msg_debug_comma)
    LDI   ZH, hi8(msg_debug_comma)
    RCALL USART_Send_String
    MOV   R24, R19               ; Send Y coordinate
    RCALL USART_Send_Digit
    LDI   ZL, lo8(msg_debug_close)
    LDI   ZH, hi8(msg_debug_close)
    RCALL USART_Send_String
    
    POP   XH
    POP   XL
    POP   R21
    POP   R20
    POP   R19
    POP   R18
    POP   R17
    POP   R16
    RET

; Update LCD display with current score
Snake_Update_LCD:
    PUSH  R16
    PUSH  R17
    PUSH  R18
    PUSH  R19
    PUSH  R20
    
    ; Clear LCD display
    LDI   R24, LCD_CLEAR
    RCALL LCD_Command
    RCALL Delay_LCD_5_Milliseconds
    
    ; Display "SKOR: " string
    LDI   R30, lo8(lcd_score_string)
    LDI   R31, hi8(lcd_score_string)
    RCALL LCD_Display_String
    
    ; Display score value
    LDS   R20, game_score     ; Load current score
    MOV   R16, R20            ; Copy for processing
    
    ; Convert score to digits (assuming score < 100)
    CLR   R17                 ; Tens digit
    CLR   R18                 ; Units digit
    
    ; Extract tens
extract_tens_score:
    CPI   R16, 10
    BRLO  extract_units_score
    SUBI  R16, 10
    INC   R17
    RJMP  extract_tens_score
    
extract_units_score:
    MOV   R18, R16            ; Units = remainder
    
    ; Display tens (if not zero)
    CPI   R17, 0
    BREQ  display_units_score
    MOV   R24, R17
    LDI   R25, '0'
    ADD   R24, R25            ; Convert to ASCII
    RCALL LCD_Data
    
display_units_score:
    ; Always display units
    MOV   R24, R18
    LDI   R25, '0'
    ADD   R24, R25            ; Convert to ASCII
    RCALL LCD_Data
    
    POP   R20
    POP   R19
    POP   R18
    POP   R17
    POP   R16
    RET

; Show game over screen on LCD 
Snake_Show_Game_Over_Screen:
    PUSH  R16
    PUSH  R17
    PUSH  R18
    PUSH  R19
    PUSH  R20
    
    ; Clear LCD
    LDI   R24, LCD_CLEAR
    RCALL LCD_Command
    RCALL Delay_LCD_5_Milliseconds
    
    ; Set cursor to center of first line (position 2)
    LDI   R24, 0x80 | 2       ; Set DDRAM address to 0x02 (line 1, position 2)
    RCALL LCD_Command
    
    ; Display "GAME OVER!"
    LDI   R30, lo8(lcd_game_over_string)
    LDI   R31, hi8(lcd_game_over_string)
    RCALL LCD_Display_String
    
    ; Set cursor to beginning of second line
    LDI   R24, LCD_SET_CURSOR_LINE2
    RCALL LCD_Command
    
    ; Display "Skor Akhir: "
    LDI   R30, lo8(lcd_final_score_string)
    LDI   R31, hi8(lcd_final_score_string)
    RCALL LCD_Display_String
    
    ; Display final score value (same logic as Snake_Update_LCD)
    LDS   R20, game_score     ; Load final score
    MOV   R16, R20            ; Copy for processing
    
    ; Convert score to digits
    CLR   R17                 ; Tens digit
    CLR   R18                 ; Units digit
    
extract_tens_final:
    CPI   R16, 10
    BRLO  extract_units_final
    SUBI  R16, 10
    INC   R17
    RJMP  extract_tens_final
    
extract_units_final:
    MOV   R18, R16            ; Units = remainder
    
    ; Display tens (if not zero)
    CPI   R17, 0
    BREQ  display_units_final
    MOV   R24, R17
    LDI   R25, '0'
    ADD   R24, R25            ; Convert to ASCII
    RCALL LCD_Data
    
display_units_final:
    ; Always display units
    MOV   R24, R18
    LDI   R25, '0'
    ADD   R24, R25            ; Convert to ASCII
    RCALL LCD_Data
    
    ; Wait a bit, then show restart message
    RCALL Delay_LCD_50_Milliseconds
    RCALL Delay_LCD_50_Milliseconds
    RCALL Delay_LCD_50_Milliseconds  ; Total ~150ms delay
    
    ; Clear second line and show restart message
    LDI   R24, LCD_SET_CURSOR_LINE2
    RCALL LCD_Command
    
    ; Clear the line with spaces
    LDI   R19, 16             ; 16 characters
clear_line_game_over:
    LDI   R24, ' '
    RCALL LCD_Data
    DEC   R19
    BRNE  clear_line_game_over
    
    ; Reset cursor to beginning of second line
    LDI   R24, LCD_SET_CURSOR_LINE2
    RCALL LCD_Command
    
    ; Display restart message
    LDI   R30, lo8(lcd_restart_string)
    LDI   R31, hi8(lcd_restart_string)
    RCALL LCD_Display_String
    
    POP   R20
    POP   R19
    POP   R18
    POP   R17
    POP   R16
    RET

; Draw game board using row-based approach
Snake_Draw_Game_Board_Simple:
    PUSH  R16
    PUSH  R17
    PUSH  R18
    PUSH  R19
    PUSH  R20
    PUSH  R21
    PUSH  R22
    PUSH  XL
    PUSH  XH
    
    ; Clear ALL registers first
    LDI   R20, 8
    LDI   R21, 1
    
clear_all_regs_simple:
    LDI   R24, 0
    MOV   R25, R21
    LDI   R26, 0x00
    RCALL LedControl_SpiTransfer
    INC   R21
    DEC   R20
    BRNE  clear_all_regs_simple
    
    ; Build row data for each row (0-7)
    LDI   R18, 0
    
process_row_loop_simple:
    CPI   R18, 8
    BRSH  draw_simple_done_func
    
    ; Initialize row data for this row
    LDI   R22, 0x00
    
    ; Check if food is in this row
    LDS   R19, food_y
    CP    R18, R19
    BRNE  check_snake_in_row_simple
    
    ; Add food bit - calculate bit position for food_x
    LDS   R20, food_x
    LDI   R21, 0x80           ; Start with bit 7 (leftmost)
    CPI   R20, 0              ; If food_x == 0, use bit 7
    BREQ  add_food_bit_simple
    
shift_food_bit_simple:
    LSR   R21                 ; Shift right for each position
    DEC   R20
    BRNE  shift_food_bit_simple
    
add_food_bit_simple:
    OR    R22, R21            ; Add food bit to row data
    
check_snake_in_row_simple:
    ; Check all snake segments for this row
    LDS   R19, snake_length
    LDI   R20, 0              ; Snake segment index
    
check_snake_segment_simple:
    CP    R20, R19
    BRSH  send_row_data_simple ; If checked all segments, send row
    
    ; Get snakeY[R20] 
    LDI   XL, lo8(snake_y)
    LDI   XH, hi8(snake_y)
    ADD   XL, R20
    LDI   R16, 0
    ADC   XH, R16
    LD    R16, X              ; R16 = snakeY[R20]
    
    ; Check if this segment is in current row
    CP    R18, R16
    BRNE  next_snake_segment_simple
    
    ; This segment is in current row, get its X position
    LDI   XL, lo8(snake_x)
    LDI   XH, hi8(snake_x)
    ADD   XL, R20
    LDI   R16, 0
    ADC   XH, R16
    LD    R21, X              ; R21 = snakeX[R20]
    
    ; Calculate bit position for this X coordinate
    PUSH  R21                 ; Save X coordinate
    LDI   R21, 0x80           ; Start with bit 7 (leftmost)
    POP   R16                 ; Restore X coordinate
    CPI   R16, 0              ; If X == 0, use bit 7
    BREQ  add_snake_bit_simple
    
shift_snake_bit_simple:
    LSR   R21                 ; Shift right for each position
    DEC   R16
    BRNE  shift_snake_bit_simple
    
add_snake_bit_simple:
    OR    R22, R21            ; Add snake bit to row data
    
next_snake_segment_simple:
    INC   R20                 ; Next snake segment
    RJMP  check_snake_segment_simple
    
send_row_data_simple:
    ; Send row data to MAX7219
    ; Register address = row + 1 (MAX7219 uses 1-8, not 0-7)
    LDI   R24, 0              ; Device address (0 for single device)
    MOV   R25, R18            ; Row number (0-7)
    INC   R25                 ; Convert to register address (1-8)
    MOV   R26, R22            ; Row data
    RCALL LedControl_SpiTransfer
    
    INC   R18                 ; Next row
    RJMP  process_row_loop_simple
    
draw_simple_done_func:
    POP   XH
    POP   XL
    POP   R22
    POP   R21
    POP   R20
    POP   R19
    POP   R18
    POP   R17
    POP   R16
    RET

; String messages stored in program memory


msg_init:
    .ascii "Snake Game Starting...\r\n"
    .byte 0
msg_manual_test:
    .ascii "Initializing MAX7219...\r\n"
    .byte 0
msg_snake_init:
    .ascii "Snake initialized: Head(3,4), Body(2,4), Tail(1,4), DIR_RIGHT\r\n"
    .byte 0
msg_snake_start:
    .ascii "Starting snake game...\r\n"
    .byte 0
msg_debug_pause_toggle:
    .ascii "DEBUG: Pause toggle\r\n"
    .byte 0
msg_debug_restart:
    .ascii "DEBUG: Restart triggered\r\n"
    .byte 0
msg_interrupt_called:
    .ascii "INT!\r\n"
    .byte 0
msg_debug_paused_simple:
    .ascii "PAUSED\r\n"
    .byte 0
msg_debug_running_simple:
    .ascii "RUNNING\r\n"
    .byte 0
msg_debug_pause_path:
    .ascii "INT-PAUSE\r\n"
    .byte 0
msg_debug_restart_path:
    .ascii "INT-RESTART\r\n"
    .byte 0
msg_interrupt_triggered:
    .ascii "INT!\r\n"
    .byte 0
msg_main_loop_debug:
    .ascii "LOOP\r\n"
    .byte 0
msg_interrupt_setup_complete:
    .ascii "INT-SETUP-OK\r\n"
    .byte 0
msg_pin_setup:
    .ascii "PIN-SETUP\r\n"
    .byte 0
msg_edge_config:
    .ascii "EDGE-CONFIG\r\n"
    .byte 0
msg_int_enable:
    .ascii "INT-ENABLE\r\n"
    .byte 0
msg_int_disabled:
    .ascii "INT-DISABLED\r\n"
    .byte 0
msg_button_low:
    .ascii "BTN-LOW\r\n"
    .byte 0
msg_portd_state:
    .ascii "PORTD="
    .byte 0
msg_portb_state:
    .ascii " PORTB="
    .byte 0
msg_portc_state:
    .ascii " PORTC="
    .byte 0
msg_button_high:
    .ascii "BTN-HIGH\r\n"
    .byte 0
msg_button_pressed:
    .ascii "BTN-PRESSED\r\n"
    .byte 0
msg_debug_game_over_flag:
    .ascii "DEBUG: game_over_flag = "
    .byte 0
msg_debug_newline:
    .ascii "\r\n"
    .byte 0
msg_debug_is_paused_before:
    .ascii "DEBUG: is_paused before = "
    .byte 0
msg_debug_paused:
    .ascii "DEBUG: Set to PAUSED\r\n"
    .byte 0
msg_debug_unpaused:
    .ascii "DEBUG: Set to UNPAUSED\r\n"
    .byte 0
msg_debug_running_game:
    .ascii "DEBUG: Running game logic\r\n"
    .byte 0
msg_debug_skipped_paused:
    .ascii "DEBUG: Skipped - game is paused\r\n"
    .byte 0
msg_debug_skipped_game_over:
    .ascii "DEBUG: Skipped - game is over\r\n"
    .byte 0
msg_debug_main_paused:
    .ascii "MAIN: Game is PAUSED\r\n"
    .byte 0
msg_debug_main_not_paused:
    .ascii "MAIN: Game is NOT PAUSED\r\n"
    .byte 0
msg_snake_moved:
    .ascii "Snake moved\r\n"
    .byte 0
msg_btn_up:
    .ascii "UP pressed\r\n"
    .byte 0
msg_btn_down:
    .ascii "DOWN pressed\r\n"
    .byte 0
msg_btn_left:
    .ascii "LEFT pressed\r\n"
    .byte 0
msg_btn_right:
    .ascii "RIGHT pressed\r\n"
    .byte 0
msg_debug_pos:
    .ascii "Head at ("
    .byte 0
msg_debug_comma:
    .ascii ","
    .byte 0  
msg_debug_close:
    .ascii ")\r\n"
    .byte 0
msg_debug_before_wrap:
    .ascii "Before wrap: ("
    .byte 0
msg_debug_wrap_left:
    .ascii "Wrapped left edge\r\n"
    .byte 0
msg_debug_wrap_right:
    .ascii "Wrapped right edge\r\n"
    .byte 0
msg_debug_wrap_up:
    .ascii "Wrapped top edge\r\n"
    .byte 0
msg_debug_wrap_down:
    .ascii "Wrapped bottom edge\r\n"
    .byte 0
msg_debug_collision:
    .ascii "Body collision detected!\r\n"
    .byte 0
msg_food_eaten:
    .ascii "Food eaten! Score increased\r\n"
    .byte 0
msg_food_generated:
    .ascii "Food generated at ("
    .byte 0
msg_game_paused:
    .ascii "Game Paused\r\n"
    .byte 0
msg_game_resumed:
    .ascii "Game Resumed\r\n"
    .byte 0

; LCD Display Strings
lcd_score_string:
    .ascii "SKOR: "
    .byte 0
lcd_game_over_string:
    .ascii "GAME OVER!"
    .byte 0
lcd_final_score_string:
    .ascii "Skor Akhir: "
    .byte 0
lcd_restart_string:
    .ascii "Press to Start  "
    .byte 0
lcd_paused_string:
    .ascii "PAUSED"
    .byte 0
lcd_spaces_string:
    .ascii "      "  ; 6 spaces to clear "PAUSED"
    .byte 0