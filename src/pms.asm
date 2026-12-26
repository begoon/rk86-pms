;=============================================================================
; Музыкальная система МС 3.2 для Радио-86РК (PMS.PKI)
; А. Андреев, «Радио» № 10, 1988
;
; Восстановленный исходный текст. Собирается asm8080 байт в байт в PMS.PKI.
; Программа происходит от The Music System (Software Technology Corp., 1977)
; для Sol-20 и других машин с шиной S-100. Строка "STC" в заголовке - адрес той же
; подпрограммы в MUSIC.HEX.
;
; Звук - выход INTE процессора: EI - 1, DI - 0. Генератор - tone_loop.
;=============================================================================


;-----------------------------------------------------------------------------
; Память и порты
;-----------------------------------------------------------------------------
stack_top           equ 35FFh         ; ОЗУ 16 КБ: ниже рабочей области Монитора
file_area           equ 15EAh         ; партитура, за ней объектный код
dma_mode            equ 0E008h        ; ВТ57: регистр режима
dma_off             equ 80h           ; все каналы запрещены: экран погашен

;-----------------------------------------------------------------------------
; Подпрограммы Монитора
;-----------------------------------------------------------------------------
mon_start           equ 0F800h        ; запуск Монитора
mon_getc            equ 0F803h        ; A = символ с клавиатуры
mon_tape_in         equ 0F806h        ; A = байт с ленты
mon_putc            equ 0F809h        ; символ C на экран
mon_tape_out        equ 0F80Ch        ; байт C на ленту
mon_kbhit           equ 0F812h        ; A = FFh, если нажата клавиша
mon_screen_on       equ 0F82Dh        ; включить отображение

;-----------------------------------------------------------------------------
; Клавиши
;-----------------------------------------------------------------------------
key_break           equ 03h           ; УС+С или F4
key_delete          equ 04h           ; УС+D
key_left            equ 08h           ; УС+H
key_insert          equ 09h           ; УС+I
key_enter           equ 0Dh           ; ВК
key_right           equ 18h           ; УС+X
key_ar2             equ 1Bh           ; АР2: AP2 Y строка столбец - курсор
key_clear           equ 1Fh           ; очистка экрана

;-----------------------------------------------------------------------------
; Лента
;-----------------------------------------------------------------------------
sync_byte           equ 0E6h
search_sync         equ 0FFh          ; mon_tape_in: искать синхробайт
no_search           equ 8             ; любое другое значение

;-----------------------------------------------------------------------------
; Партитура и ноты
; Нота - пара байтов: длительность, код. Биты кода: 7 - ниже до,
; 6 - бемоль, 5 - диез, 4 - бекар, 3-0 - ступень. 70h - пауза.
;-----------------------------------------------------------------------------
file_end_mark       equ 1             ; вместо длины строки
minus               equ 80h
flat                equ 40h
sharp               equ 20h
natural             equ 10h
rest                equ 70h
voice_buffer_size   equ 66            ; 33 пары

;-----------------------------------------------------------------------------
; Объектный код
; Таблица: 26 описателей по 4 байта - смещение кода (2), tempo_scale, tempo.
;-----------------------------------------------------------------------------
part_table_size     equ 112           ; из них описателей 26*4 = 104
end_of_part         equ 0FFh          ; вместо длительности
no_tone             equ 0FFh          ; вместо периода
op_jnz              equ 0C2h          ; код JNZ; следующий код, C3h, - JMP

;-----------------------------------------------------------------------------
; Разное
;-----------------------------------------------------------------------------
insert_off          equ 55h           ; редактор: замена
insert_on           equ 0AAh          ; редактор: вставка
text_end            equ 0FFh
table_end           equ 0FFh

                    org 0

;=============================================================================
; НАЧАЛЬНЫЙ ЗАПУСК
;=============================================================================

;-----------------------------------------------------------------------------
; Запуск директивой G0
; Верхняя граница памяти для партитуры и объектного кода вписывается прямо
; в команды check_memory. Затем печатается заставка, область переменных
; обнуляется, партитура очищается.
; Последние шаги собраны на стеке как цепочка адресов возврата:
; clear (85h байт), clear (ещё 256: A = 0), cmd_new, main.
;-----------------------------------------------------------------------------
start:              lxi h,stack_top-3
                    lxi b,-30                     ; запас 30 байтов под стек
                    dad b
                    mov a,l
                    sta check_top_low+1           ; граница - операнды SUI и SBI
                    mov a,h
                    sta check_top_high+1
                    mvi a,'>'                     ; приглашение
                    sta prompt_instruction+1
                    push h                        ; HL = верхняя граница, напечатать позже
                    lxi h,title_text
                    call print_z
                    lxi h,file_area               ; начало области партитуры
                    call print_word
                    pop h
                    call print_word
                    call print_crlf
                    lxi h,main                    ; 4: в главный цикл
                    push h
                    lxi h,cmd_new                 ; 3: пустая партитура
                    push h
                    lxi h,clear                   ; 2 и 1: обнулить память от line_buffer
                    push h
                    push h
                    lxi h,line_buffer
                    mvi a,85h
                    ret

;=============================================================================
; ДИАЛОГ
;=============================================================================

;-----------------------------------------------------------------------------
; Главный цикл
; Подпрограммы команд возвращаются сюда по RET.
;-----------------------------------------------------------------------------
main:               lxi sp,stack_top
                    call mon_screen_on            ; после исполнения дисплей выключен
warm:               lxi sp,stack_top
                    call print_crlf
next_line_input:    lxi sp,stack_top
                    lxi h,main                    ; адрес возврата для команд
                    push h
                    lxi h,line_length
                    shld error_line               ; если будет ошибка, печатать эту строку
                    inx h
                    mvi e,2                       ; E = длина строки + 2
prompt_instruction: mvi a,'>'                     ; '>' или '+', меняет команда A
                    call print_char
                    lda stages                    ; остались этапы после команды R
                    ora a
                    jz read_line                  ; нет - ждать ввода
                    dcr a
                    sta stages
                    cpi 2                         ; 2 - загрузить (в этой версии 3 никто не записывает)
                    lxi d,line_buffer+1
                    jz cmd_get
                    lhld operand2                 ; второй операнд становится первым
                    shld operand1
                    lxi h,0
                    shld operand2
                    cpi 1
                    jz cmd_score                  ; 1 - компилировать
                    jmp play                      ; 0 - играть

;-----------------------------------------------------------------------------
; Ввод строки с клавиатуры
; Каждый проход кончается RET, который возвращает снова на read_line.
; HL - место в line_buffer, E - длина строки + 2.
;-----------------------------------------------------------------------------
read_line:          lxi b,read_line
                    push b
                    call poll_key                 ; Z - клавиша не нажата
                    rz
                    cpi key_left
                    jz @backspace
                    mov m,a
                    cpi key_enter
                    jz line_entered
                    cpi ' '
                    rc                            ; прочие управляющие коды не принимаются
                    jnz @echo
                    mvi a,2                       ; пробел в самом начале строки...
                    cmp e
                    jnz @space
                    lda auto_mode                 ; ...при включённой автонумерации
                    ora a
                    jnz auto_number               ; печатает номер строки
@space:             mvi a,' '
@echo:              cpi 7Fh
                    rnc
                    call print_char
                    mvi a,72                      ; не больше 70 символов
                    cmp e
                    jc @erase                     ; лишний символ стереть с экрана
                    inx h
                    inr e
                    ret
@backspace:         mvi a,2
                    cmp e
                    rz                            ; стирать нечего
                    dcx h
                    dcr e
@erase:             mvi a,key_left
                    call print_char
                    mvi a,' '
                    call print_char
                    mvi a,key_left
                    jmp print_char

;-----------------------------------------------------------------------------
; Автонумерация: номер последней строки + 10h
; Номер печатается и записывается в буфер, как если бы его набрали.
;-----------------------------------------------------------------------------
auto_number:        push h
                    lxi b,0FFFFh                  ; поиск несуществующей строки обходит весь текст...
                    call find_line
                    lhld last_line                ; ...и оставляет здесь номер последней
                    lxi b,10h
                    dad b
                    call print_word
                    pop d                         ; DE - место в буфере
                    mov a,h
                    call high_digit
                    mov a,h
                    call low_digit
                    mov a,l
                    call high_digit
                    mov a,l
                    call low_digit
                    mvi a,' '
                    stax d
                    inx d
                    xchg
                    mvi e,7                       ; 5 символов набрано
                    ret

;-----------------------------------------------------------------------------
; Шестнадцатеричная цифра в строку (DE)
; high_digit - старшая тетрада A, low_digit - младшая.
;-----------------------------------------------------------------------------
high_digit:         rar
                    rar
                    rar
                    rar
low_digit:          ani 0Fh
                    cpi 10
                    jc @decimal
                    adi 'A'-'9'-1
@decimal:           adi '0'
                    stax d
                    inx d
                    ret

;-----------------------------------------------------------------------------
; Строка введена: номер или команда?
; STC: 0046
;-----------------------------------------------------------------------------
line_entered:       call print_crlf
                    pop h                         ; убрать адрес возврата read_line
                    lxi h,line_length
                    mov m,e                       ; длина вместе с байтом длины и ВК
                    dcr e
                    dcr e
                    rz                            ; пустая строка
                    inx h
                    mov a,m
                    push h
                    xchg                          ; DE - первый символ
                    cpi '9'+1
                    jc store_line                 ; строка партитуры
@skip_word:         inx d                         ; значима только первая буква команды
                    ldax d
                    cpi ' '+1
                    jnc @skip_word
                    call parse_number
                    shld operand1
                    call parse_number
                    shld operand2
                    pop d                         ; DE - имя команды
                    ldax d
                    lxi h,commands-2
                    call dispatch                 ; найдена - сюда не вернётся
                    jmp show_error_line

;-----------------------------------------------------------------------------
; Ошибка с сообщением
; Текст, до 0FFh, стоит сразу после CALL error. Затем печатается строка
; с ошибкой, на месте символа (DE) - знак вопроса.
; STC: 0095
;-----------------------------------------------------------------------------
error:              call print_message
show_error_line:    ldax d
                    cpi key_enter
                    jnz @mark
                    dcx d                         ; ошибка в конце строки: пометить последний символ
                    ldax d
@mark:              push psw
                    mvi a,'?' | 80h               ; с битом 7 символ не спутать с набранным '?'
                    stax d
                    lhld error_line
                    call print_line               ; печатает от следующего байта
                    pop psw
                    stax d
cancel_stages:      xra a
                    sta stages
                    lda compiling                 ; ошибка при компиляции?
                    ora a
                    jz warm                       ; нет
                    xra a
                    sta compiling
                    jmp cmd_edit                  ; да - сразу редактировать эту строку

;-----------------------------------------------------------------------------
; То же, но без печати строки с ошибкой
;-----------------------------------------------------------------------------
error_no_line:      lxi h,cancel_stages
                    push h

;-----------------------------------------------------------------------------
; Печать " ++ текст ++ ", текст - после CALL error
;-----------------------------------------------------------------------------
print_message:      lxi h,message_marks
                    call print_text
                    pop h                         ; адрес возврата из print_message
                    xthl                          ; HL - текст, на стек - адрес возврата
                    call print_text
                    lxi h,message_marks
                    call print_text
                    jmp print_crlf

;-----------------------------------------------------------------------------
; Команда A: автонумерация
;-----------------------------------------------------------------------------
cmd_auto:           lda auto_mode
                    cma
                    sta auto_mode
                    lda prompt_instruction+1
                    xri '>' ^ '+'                 ; '>' <-> '+'
                    sta prompt_instruction+1
                    jmp warm

;-----------------------------------------------------------------------------
; Команда M: список команд
;-----------------------------------------------------------------------------
cmd_menu:           lxi h,menu_text
                    call print_z
                    jmp next_line_input

;=============================================================================
; СТРОЧНЫЙ РЕДАКТОР
;=============================================================================

;-----------------------------------------------------------------------------
; Команда E: редактировать строку
; Без операнда - строку, на которой остановилась компиляция.
; Сюда же приходит ошибка компиляции.
;-----------------------------------------------------------------------------
cmd_edit:           call beep
                    push h
                    push b
                    lxi h,line_buffer
                    mvi b,70
@clear:             mvi m,0
                    inx h
                    dcr b
                    jnz @clear
                    pop b
                    pop h
                    call get_operand
                    jnz edit_line
edit_current_line:  lhld edit_line_number
                    mov a,h
                    ora l
                    jz warm
edit_line:          shld edit_line_number
                    mov b,h
                    mov c,l
                    call find_line
                    jnz err_no_line               ; "строка отсутствует"
                    lxi h,line_length
                    ldax d                        ; длина строки, она же счётчик
                    mov b,a
                    call copy_bytes
                    jmp edit_screen

;-----------------------------------------------------------------------------
; Курсор в позицию: E - столбец, D - строка
;-----------------------------------------------------------------------------
set_cursor:         push b
                    push psw
                    mvi c,key_ar2
                    call mon_putc
                    mvi c,'Y'
                    call mon_putc
                    mvi a,' '
                    add d
                    mov c,a
                    call mon_putc
                    mvi a,' '
                    add e
                    mov c,a
                    call mon_putc
                    pop psw
                    pop b
                    ret

;-----------------------------------------------------------------------------
; Звуковой сигнал и пауза
;-----------------------------------------------------------------------------
beep:               push b
                    push psw
                    mvi c,7
                    call mon_putc
                    lxi b,0C000h
@delay:             dcx b
                    mov a,b
                    ora c
                    jnz @delay
                    pop psw
                    pop b
                    ret

;-----------------------------------------------------------------------------
; Экран редактора
;-----------------------------------------------------------------------------
edit_screen:        lda line_length
                    dcr a                         ; длина без самого байта длины
                    sta line_length
                    mvi a,insert_off
                    sta insert_mode
                    mvi c,key_clear
                    call mon_putc
                    lxi h,edit_help_text
                    call print_z
                    lxi d,1000h                   ; строка 16, столбец 0
                    xchg
                    shld edit_cursor
                    xchg
edit_redraw:        lxi d,1000h
                    call set_cursor
                    lxi h,blank_text              ; стереть старую строку
                    call print_z
                    lxi d,1000h
                    call set_cursor
                    lxi h,line_buffer
@print:             mov a,m
                    cpi key_enter
                    jz edit_place_cursor
                    mov c,m
                    call mon_putc
                    inx h
                    jmp @print

edit_place_cursor:  lhld edit_cursor
                    xchg
                    call set_cursor
edit_key:           call mon_getc
                    cpi key_left
                    jz edit_left
                    cpi key_right
                    jz edit_right
                    cpi key_insert
                    jz edit_insert
                    cpi key_delete
                    jz edit_delete
                    cpi key_enter
                    jz edit_done
                    sta edit_char
                    lda insert_mode
                    cpi insert_on
                    jnz @store                    ; режим замены
                    lxi d,line_buffer             ; раздвинуть строку от курсора до конца
                    lhld edit_cursor
                    mvi h,0
                    dad d
                    dcx h
                    push h                        ; адрес символа перед курсором
                    lda line_length
                    mov l,a
                    mvi h,0
                    dad d
                    pop d
@open:              mov a,m
                    inx h
                    mov m,a
                    dcx h
                    dcx h
                    mov a,l
                    cmp e
                    jnz @open
                    lda line_length
                    inr a
                    sta line_length
@store:             lxi d,line_buffer
                    lhld edit_cursor
                    lda insert_mode
                    cpi insert_on
                    jz @put
                    lda line_length
                    dcr a                         ; в режиме замены за конец строки нельзя
                    cmp l
                    jz edit_refuse
@put:               inr l
                    shld edit_cursor
                    mvi h,0
                    dad d
                    dcx h
                    lda edit_char
                    mov m,a
                    jmp edit_redraw

;-----------------------------------------------------------------------------
; Курсор влево
;-----------------------------------------------------------------------------
edit_left:          lhld edit_cursor
                    mov a,l
                    cpi 0
                    jz edit_key
                    dcr l
                    shld edit_cursor
                    jmp edit_place_cursor

;-----------------------------------------------------------------------------
; Курсор вправо
;-----------------------------------------------------------------------------
edit_right:         lhld edit_cursor
                    mov a,l
                    cpi 48                        ; дальше столбца 48 нельзя
                    jz edit_key
                    lda line_length
                    inr l
                    cmp l
                    jz edit_key
                    shld edit_cursor
                    jmp edit_place_cursor

;-----------------------------------------------------------------------------
; Удалить символ под курсором
;-----------------------------------------------------------------------------
edit_delete:        lhld edit_cursor
                    lda line_length
                    dcr a
                    cmp l
                    jz edit_refuse
                    mvi h,0
                    lxi d,line_buffer
                    dad d
                    push h
                    lda line_length
                    mov l,a
                    mvi h,0
                    dad d
                    xchg
                    pop h
@close:             inx h
                    mov a,m
                    dcx h
                    mov m,a
                    inx h
                    mov a,l
                    cmp e
                    jnz @close
                    lda line_length
                    dcr a
                    jz edit_key
                    sta line_length
                    jmp edit_redraw

;-----------------------------------------------------------------------------
; Включить или выключить вставку
;-----------------------------------------------------------------------------
edit_insert:        lda insert_mode
                    cma
                    sta insert_mode
                    lxi d,1708h                   ; строка 23, столбец 8
                    call set_cursor
                    cpi insert_on
                    jnz @off
                    lxi h,insert_text
@status:            call print_z
                    lhld edit_cursor
                    xchg
                    call set_cursor
                    jmp edit_key
@off:               lxi h,blank_text
                    jmp @status

;-----------------------------------------------------------------------------
; Конец редактирования
;-----------------------------------------------------------------------------
edit_done:          mvi c,key_clear
                    call mon_putc
                    jmp edit_save

;-----------------------------------------------------------------------------
; Сигнал: действие невозможно
;-----------------------------------------------------------------------------
edit_refuse:        mvi c,7
                    call mon_putc
                    jmp edit_key

;-----------------------------------------------------------------------------
; Записать отредактированную строку в партитуру
;-----------------------------------------------------------------------------
edit_save:          lda line_length
                    inr a
                    sta line_length
                    lxi h,line_buffer
                    call print_text
                    lxi h,line_buffer
                    mov d,h                       ; DE - начало строки, как после ввода
                    mov e,l
                    mvi c,1
@length:            inr c
                    mov a,m
                    inx h
                    cpi key_enter
                    jnz @length
                    mov a,c
                    cpi 6                         ; короче "0010 " быть не может
                    jc @too_short
                    sta line_length
                    jmp store_line
@too_short:         lxi h,short_line_text
                    call print_text
                    call print_crlf
                    jmp edit_current_line         ; начать редактирование заново

;=============================================================================
; ФАЙЛ ПАРТИТУРЫ
;=============================================================================

;-----------------------------------------------------------------------------
; Команда G: ввод партитуры с ленты
;-----------------------------------------------------------------------------
cmd_get:            lxi h,file_area
                    call operand_or_default
                    shld file_start
                    shld file_top                 ; file_top только записывается
                    push h
                    push b
                    push d
                    call tape_load
                    call mon_screen_on            ; ввод с ленты выключает дисплей
                    pop d
                    pop b
                    pop h
                    jmp cmd_verify                ; показать размер

signature:          db "ALAN  26.11.1987   moskwa"      ; к этому тексту нет обращений

;-----------------------------------------------------------------------------
; Команда W: вывод партитуры на ленту
;-----------------------------------------------------------------------------
cmd_write:          lhld file_start
                    call operand_or_default
                    push h                        ; проверить цепочку строк до конца
@line:              mov a,m
                    dcr a
                    jz @save                      ; байт 1 - конец текста
                    call add_hl_a
                    mov a,m
                    inx h
                    cpi key_enter
                    jz @line
                    jmp err_syntax
@save:              call tape_save
                    call mon_screen_on
                    jmp warm

;-----------------------------------------------------------------------------
; Копирование B байтов из (DE) в (HL)
;-----------------------------------------------------------------------------
copy_bytes:         ldax d
                    mov m,a
                    inx d
                    inx h
                    dcr b
                    jnz copy_bytes
                    ret

;-----------------------------------------------------------------------------
; Команда D: удалить строки
; STC: 00C4
;-----------------------------------------------------------------------------
cmd_delete:         call get_operand
                    rz                            ; без операнда не удаляет ничего
                    sub a                         ; длина 0: после удаления нечего вставлять
                    sta line_length
                    mov b,h
                    mov c,l
                    call find_line
                    push d                        ; граница удаляемого участка
                    push d                        ; лишнее слово снимет POP B в store_line
                    jnz @range                    ; такой строки нет - начать со следующей
                    call next_line                ; DE - следующая строка
                    lhld operand2
                    mov a,h
                    ora l
                    jz delete_range
@range:             lhld operand2
                    mov a,h
                    ora l
                    jz warm
                    mov b,h
                    mov c,l
                    call find_line
                    jnz delete_range
                    jmp delete_through            ; последняя строка участка тоже удаляется

;-----------------------------------------------------------------------------
; Записать строку из line_buffer в партитуру
; Сначала удаляется строка с тем же номером, потом вставляется новая.
; Формат строки: длина (вместе с собой и ВК), текст с номером, ВК.
; За последней строкой - байт 1.
; STC: 00F4
;-----------------------------------------------------------------------------
store_line:         call parse_number
@after_number:      cpi key_enter
                    jz show_error_line            ; номер без текста - ошибка
                    cpi ' '
                    inx d
                    ldax d
                    jz @after_number
                    mov b,h
                    mov c,l
                    call find_line
                    push d
                    jnz insert_line               ; такой строки нет, удалять нечего
                    push d
delete_through:     call next_line                ; DE - следующая строка
delete_range:       pop b
                    lhld file_end
                    call copy_up_to               ; (DE)..file_end -> (BC)
                    mov h,b
                    mov l,c
                    shld file_end
insert_line:        pop b                         ; BC - место вставки
                    lhld file_end
                    push h
                    lda line_length
                    call add_hl_a
                    lxi d,line_buffer
                    call check_memory
                    shld file_end
                    mvi m,file_end_mark           ; новый признак конца
                    pop d
                    call copy_backward            ; раздвинуть текст
@copy:              lxi d,line_length
                    mov h,d
                    mov l,e
                    mov a,m
                    call add_hl_a
                    call copy_up_to               ; записать строку вместе с байтом длины
                    jmp next_line_input           ; без перевода строки

;-----------------------------------------------------------------------------
; Поиск строки с номером BC
; Выход: Z - найдена, DE - её начало.
;        NZ - нет; DE - строка с большим номером или конец текста.
; last_line - номер последней просмотренной строки.
; STC: 0139
;-----------------------------------------------------------------------------
find_line:          lhld file_start
find_line_check:    xchg
                    call check_file_end
                    push d
                    call skip_and_parse
                    shld last_line
                    pop d
                    mov a,l
                    sub c
                    mov l,a
                    mov a,h
                    sbb b
                    jc next_line
                    ora l
                    ret

next_line:          xchg                          ; HL += длина строки
                    mov a,m
                    call add_hl_a
                    jmp find_line_check

;-----------------------------------------------------------------------------
; Проверка на конец текста
; В конце текста выходит сразу из вызвавшей подпрограммы, с NZ.
; STC: 0157
;-----------------------------------------------------------------------------
check_file_end:     ldax d
                    dcr a
                    rnz
                    pop psw                       ; убрать свой адрес возврата
                    sub a
                    inr a
                    ret

;-----------------------------------------------------------------------------
; Команда L: показать партитуру
; STC: 015E
;-----------------------------------------------------------------------------
cmd_list:           call get_operand
                    mov b,h
                    mov c,l
                    jnz @from
                    dcx h                         ; без операндов - до строки FFFF
                    shld operand2
@from:              call find_line
                    lhld operand2
                    mov b,h                       ; номер, на котором остановиться
                    mov c,l
                    jz @print
@line:              call check_file_end
                    push d
                    call skip_and_parse
                    pop d
                    mov a,c
                    sub l
                    mov a,b
                    sbb h
                    rc                            ; номер больше последнего
@print:             xchg
                    call print_line
                    xchg
                    inx d
                    jmp @line

;-----------------------------------------------------------------------------
; Команда N: новая партитура
; STC: 018B
;-----------------------------------------------------------------------------
cmd_new:            lxi h,file_area
                    call operand_or_default
                    shld file_start
                    mvi m,file_end_mark
                    lxi h,0
                    shld edit_line_number
                    shld last_line

;-----------------------------------------------------------------------------
; Команда V: границы партитуры
; С операндом - принять партитуру по этому адресу (в STC это команда FILE).
; STC: 0196
;-----------------------------------------------------------------------------
cmd_verify:         lhld file_start
                    call operand_or_default
                    shld file_start
                    push h
                    db 0FEh                         ; CPI 23h: пропустить INX H
@next:              inx h                         ; после ВК - к байту длины следующей строки
                    mov a,m
                    dcr a
                    jz @end
                    call add_hl_a
                    mov a,m
                    cpi key_enter
                    jz @next
                    lxi d,line_buffer
                    jmp err_syntax                ; строка не кончается на ВК
@end:               shld file_end
                    xthl

;=============================================================================
; ПЕЧАТЬ И КЛАВИАТУРА
;=============================================================================
print_two_words:    call print_word               ; HL и слово на стеке
                    pop h
                    call print_word
                    jmp warm

;-----------------------------------------------------------------------------
; Печать HL и пробела
; STC: 01C4
;-----------------------------------------------------------------------------
print_word:         mov a,h
                    call print_byte
                    mov a,l
                    call print_byte
                    mvi a,' '
                    jmp print_char

print_byte:         push psw
                    rar
                    rar
                    rar
                    rar
                    call @digit
                    pop psw
@digit:             ani 0Fh
                    cpi 10
                    jc @decimal
                    adi 'A'-'9'-1
@decimal:           adi '0'

;-----------------------------------------------------------------------------
; Печать символа A
; Пробел останавливает печать, следующий пробел продолжает.
; STC: 01E5
;-----------------------------------------------------------------------------
print_char:         push b
                    mov c,a
                    call mon_putc
                    pop b
                    call poll_key
                    cpi ' '
                    rnz
                    call poll_key                 ; ждать любой клавиши
                    rnz
                    dcx sp                        ; вернуть адрес возврата на стек и опросить снова
                    dcx sp

;-----------------------------------------------------------------------------
; Опрос клавиатуры
; Выход: Z - не нажата, иначе A - код. УС+С - в Монитор, УС+Х - в warm.
; STC: 01F7
;-----------------------------------------------------------------------------
poll_key:           call mon_kbhit
                    ora a
                    rz
                    call mon_getc
                    cpi key_break
                    jz mon_start
                    cpi key_right
                    jz warm
                    cpi 7Fh
                    rnz
                    mvi a,7Fh
                    ret

;-----------------------------------------------------------------------------
; Печать строки до ВК или 0FFh
; print_line начинает со следующего байта: (HL) - длина строки.
;-----------------------------------------------------------------------------
print_next:         call print_char
print_line:         inx h
print_text:         mov a,m
                    cpi text_end
                    rz
                    cpi key_enter
                    jnz print_next
print_crlf:         mvi a,0Dh
                    call print_char
                    mvi a,0Ah
                    jmp print_char

;-----------------------------------------------------------------------------
; Копирование (DE)..(HL) в (BC), от начала к концу
; STC: 0215
;-----------------------------------------------------------------------------
copy_up_to:         mov a,h
                    cmp d
                    jnz @byte
                    mov a,l
                    cmp e
                    rz
@byte:              ldax d
                    stax b
                    inx d
                    inx b
                    jmp copy_up_to

;-----------------------------------------------------------------------------
; Скрытая подпись
; Печатает hidden_text и возвращается в Монитор. Вызовов нет.
;-----------------------------------------------------------------------------
hidden_signature:   lxi h,hidden_text
@char:              mov a,m
                    cpi 0
                    jz @wait
                    rlc                           ; байты сдвинуты циклически на 2 бита вправо
                    rlc
                    mov c,a
                    call mon_putc
                    inx h
                    jmp @char
@wait:              call beep
                    call beep
                    call beep
                    jmp mon_start

;-----------------------------------------------------------------------------
; Копирование с конца: из (DE-1) в (HL-1), пока DE не равно BC
; STC: 0224
;-----------------------------------------------------------------------------
copy_backward:      mov a,b
                    cmp d
                    jnz @byte
                    mov a,c
                    cmp e
                    rz
@byte:              dcx d
                    dcx h
                    ldax d
                    mov m,a
                    jmp copy_backward

;=============================================================================
; РАЗБОР ОПЕРАНДОВ
;=============================================================================

;-----------------------------------------------------------------------------
; HL = первый операнд, если задан; иначе HL не меняется
; Затем проверка, что адрес в пределах рабочей памяти.
; STC: 0233
;-----------------------------------------------------------------------------
operand_or_default: push d
                    xchg
                    call get_operand
                    jnz @given                    ; операнд задан
                    dad d                         ; HL был 0, стал прежним
@given:             pop d

;-----------------------------------------------------------------------------
; Проверка адреса HL: file_area <= HL < верхней границы
; Операнды @top_low и @top_high записывает start.
; STC: 023D
;-----------------------------------------------------------------------------
check_memory:       mov a,l
                    sui LOW(file_area)
                    mov a,h
                    sbi HIGH(file_area)
                    jc err_memory
                    mov a,l
check_top_low:      sui 0
                    mov a,h
check_top_high:     sbi 0
                    jnc err_memory
                    ret

;-----------------------------------------------------------------------------
; HL = первый операнд; Z - не задан
; STC: 0250
;-----------------------------------------------------------------------------
get_operand:        lhld operand1
                    mov a,h
                    ora l
                    ret

;-----------------------------------------------------------------------------
; Число из строки: HL = шестнадцатеричное число
; Вход: DE - перед числом (skip_and_parse) или на нём (parse_number).
; Выход: DE - символ после числа, CF.
; STC: 0256
;-----------------------------------------------------------------------------
skip_and_parse:     inx d
parse_number:       lxi h,0
                    ldax d
                    cpi ' '
                    jz skip_and_parse
@digit:             cpi ' '+2
                    rc                            ; конец числа - любой код меньше '"'
                    call hex_digit
                    push psw
                    mvi a,0F0h
                    ana h
                    jnz err_memory                ; больше четырёх цифр
                    pop psw
                    dad h
                    dad h
                    dad h
                    dad h
                    add l
                    mov l,a
                    inx d
                    ldax d
                    jmp @digit

;-----------------------------------------------------------------------------
; Переход по таблице: символ (1), адрес (2)
; Вход: A - символ, HL - таблица минус 2. Таблица отсортирована.
; Если символа нет - обычный возврат с CF.
; STC: 0279
;-----------------------------------------------------------------------------
dispatch:           inx h
                    inx h
                    cmp m
                    inx h
                    rc
                    jnz dispatch
                    pop psw                       ; вернуться не к вызвавшей, а к вызвавшей её
                    mov a,m
                    inx h
                    mov h,m
                    mov l,a
                    pchl

;=============================================================================
; КОМПИЛЯТОР
;=============================================================================

;-----------------------------------------------------------------------------
; Команда R: компилировать и играть
;-----------------------------------------------------------------------------
cmd_run:            mvi a,1
                    sta stages                    ; после компиляции главный цикл запустит play

;-----------------------------------------------------------------------------
; Команда S: только компилировать (в статье не описана)
;-----------------------------------------------------------------------------
cmd_score:          push d
                    lhld file_start
                    xchg
                    lhld file_end
                    mov a,e
                    cmp l
                    jnz @start
                    mov a,d
                    cmp h
                    pop d
                    jz @empty                     ; партитура пуста
                    jmp compile                   ; перепрыгнуть POP D: он уже выполнен
@empty:             mvi a,0
                    sta stages
                    jmp warm
@start:             pop d
compile:            lhld edit_line_number
                    shld saved_line_number
                    mvi a,1
                    sta compiling                 ; при ошибке перейти в редактор
                    lhld file_end
                    inx h                         ; объектный код - сразу за партитурой
                    call operand_or_default
                    shld object_start
                    shld part_pointer
                    mvi a,part_table_size
                    call clear
                    shld object_pointer           ; код - за таблицей параграфов
                    mvi a,compiler_state_size
                    lxi h,tempo_scale
                    call clear
                    call clear_voices
                    lhld file_start
                    xchg
                    dcx d
                    lxi h,compile_symbol          ; сюда возвращаются все операторы
                    push h
compile_line:       inx d
                    ldax d
                    dcr a                         ; байт 1 - конец текста
                    jz end_score
                    xchg
                    shld error_line
                    xchg
                    call skip_and_parse
                    shld edit_line_number         ; номер строки - для редактора

;-----------------------------------------------------------------------------
; Следующий символ партитуры
; Выход: A = символ, Z - пробел. В конце строки переходит к следующей.
; STC: 02C2
;-----------------------------------------------------------------------------
next_char:          inx d
                    ldax d
                    cpi key_enter
                    jz compile_line
                    cpi ' '
                    ret

;-----------------------------------------------------------------------------
; Главный цикл компилятора
; STC: 02CC
;-----------------------------------------------------------------------------
compile_next:       lxi sp,stack_top-3
                    call next_char
compile_symbol:     lxi h,compile_next            ; адрес возврата для операторов
                    push h
                    rz                            ; пробел
                    lxi h,operators-2
                    call dispatch                 ; не оператор - вернётся сюда
                    call parse_length
                    rnc                           ; это была длительность
                    lxi h,clef                    ; значит, нота: ключ даёт знак по умолчанию
                    mov b,m
                    call parse_step
                    inx d
                    ldax d
                    dcx d
                    lxi h,accidentals-1
                    call lookup
                    jc add_note                   ; знака альтерации нет
                    ora b
                    mov b,a
                    inx d
                    db 21h                          ; LXI H,7006h: пропустить MVI B
op_rest:            mvi b,rest                    ; $ - пауза
add_note:           lda voice
                    lxi h,voice_pointers
                    call add_hl_a
                    push d                        ; текущий символ
                    mov e,m                       ; DE = место в буфере голоса
                    inx h
                    mov d,m
                    xthl
                    xchg
                    lda note_length
                    mov m,a                       ; первый байт пары - длительность
                    inx h
                    mov c,m                       ; 0FFh, если место свободно
                    mov m,b                       ; второй - нота
                    inx d
                    ldax d
                    dcx d
                    cpi 27h                       ; ' - краткая артикуляция
                    cz articulation
                    cpi '"'                       ; " - долгая
                    cz articulation
                    cpi ','                       ; , - стаккато
                    cz staccato
                    inx h
                    xchg
                    xthl
                    mov m,d
                    dcx h
                    mov m,e
                    pop d
                    inr c                         ; место было занято: 33 пары на голос
                    jnz err_notes
                    ret

; Каждый байт сдвинут циклически на 2 бита вправо.
hidden_text:        db 0C7h,82h,43h,82h,43h,82h   ; "<1F><0A><0D><0A><0D><0A>"
                    db 43h,08h,08h,08h,08h,08h    ; "<0D>     "
                    db 08h,08h,08h,50h,13h,50h    ; "   ALA"
                    db 93h,08h,08h,08h,08h,0Dh    ; "N    4"
                    db 08h,5Bh,58h,5Ch,08h,4Ch    ; " МАЯ 1"
                    db 4Eh,0Eh,0Eh,08h,0D9h,0DBh  ; "988 ГО"
                    db 19h,58h,08h,08h,8Bh,08h    ; "ДА  . "
                    db 5Bh,0DBh,0DCh,0DAh,0DDh,58h ; "МОСКВА"
                    db 08h,8Bh,43h,82h,43h,82h    ; " .<0D><0A><0D><0A>"
                    db 0

;-----------------------------------------------------------------------------
; Стаккато: вторая половина ноты - пауза
; STC: 032E
;-----------------------------------------------------------------------------
staccato:           dcx h
                    mov a,m                       ; CF = 0 после CPI
                    rar
                    mov m,a
                    jmp add_rest_pair

;-----------------------------------------------------------------------------
; Артикуляция: 1 (') или 2 (") единицы паузы за счёт ноты
; Код ' нечётный, код " чётный: RRC различает их.
; STC: 0335
;-----------------------------------------------------------------------------
articulation:       rrc
                    mvi a,1
                    dcx h
                    dcr m
                    jc add_rest_pair              ; '
                    dcr m
                    inr a
add_rest_pair:      inx h
                    inx h
                    mov m,a
                    inx h
                    mov a,m                       ; проверка места и для второй пары
                    ana c
                    mov c,a
                    mvi m,rest
                    inx d
                    ret

;-----------------------------------------------------------------------------
; Ступень: необязательный знак и цифра 0-F
; Вход: B - знак по умолчанию. Выход: A = B = знак и ступень.
; STC: 034A
;-----------------------------------------------------------------------------
parse_step:         lxi h,signs-1
                    call lookup
                    jc @digit
                    mov b,a
                    inx d
                    ldax d
@digit:             call hex_digit
                    ora b
                    mov b,a
                    ret

;-----------------------------------------------------------------------------
; Конец такта: три голоса - в объектный код
; Голоса лежат в буферах отдельно, парами "длительность, нота". Здесь они
; сливаются в общую последовательность созвучий: берётся наименьший остаток
; длительности, записывается созвучие, остаток вычитается у каждого голоса.
; STC: 035C
;-----------------------------------------------------------------------------
end_measure:        push d
                    lhld object_pointer
                    mov b,h
                    mov c,l
                    lxi h,voice_buffers
                    shld voice_pointers
                    lxi d,voice_buffer_size
                    dad d
                    shld voice_pointers+2
                    dad d
                    shld voice_pointers+4
@chord:             mov h,b
                    mov l,c
                    mvi a,5                       ; место для созвучия и конца
                    call add_hl_a
                    lxi d,line_buffer
                    call check_memory
                    lhld voice_pointers           ; наименьшая из трёх длительностей
                    mov a,m
                    lhld voice_pointers+2
                    cmp m
                    jc @second
                    mov a,m
@second:            lhld voice_pointers+4
                    cmp m
                    jc @third
                    mov a,m
@third:             cpi no_tone
                    jz @done                      ; все три голоса кончились
                    stax b                        ; байт 0 созвучия - длительность
                    inx b
                    mov d,a                       ; D = длительность
                    lhld voice_pointers
                    lda voice_shifts
                    call voice_period             ; байты 1-3 - периоды голосов
                    shld voice_pointers
                    lhld voice_pointers+2
                    lda voice_shifts+2
                    call voice_period
                    shld voice_pointers+2
                    lhld voice_pointers+4
                    lda voice_shifts+4
                    call voice_period
                    shld voice_pointers+4
                    jmp @chord
@done:              call clear_voices
                    mov h,b
                    mov l,c
                    shld object_pointer
                    pop d
                    ret

;-----------------------------------------------------------------------------
; Очистить буферы голосов, текущий голос - первый
; STC: 03CD
;-----------------------------------------------------------------------------
clear_voices:       sub a
                    sta voice
                    lxi h,voice_buffers
                    shld voice_pointers
                    call @one
                    shld voice_pointers+2
                    call @one
                    shld voice_pointers+4
@one:               mvi a,voice_buffer_size
@fill:              mvi m,0FFh
                    inx h
                    dcr a
                    jnz @fill
                    dcx h
                    mvi m,rest                    ; не 0FFh: сторож в конце буфера
                    inx h
                    ret

;-----------------------------------------------------------------------------
; Период одного голоса для созвучия
; Вход:  A - смещение ключа голоса, HL - пара в буфере, D - длительность,
;        BC - объектный код
; Выход: байт периода в (BC), BC+1, HL - текущая пара
; STC: 03F1
;-----------------------------------------------------------------------------
voice_period:       sta voice_shift
                    xchg
                    push h
                    ldax d
                    cpi 0FFh
                    jz @ended                     ; голос кончился - до конца такта пауза
                    sub h                         ; остаток длительности
                    stax d
                    inx d
                    ldax d
                    dcx d
                    jnz @same                     ; нота ещё звучит
                    inx d
                    inx d
@same:              push psw
                    ani 8Fh                       ; знак и ступень
                    add a                         ; CF - ступень ниже до
                    jnc @positive
                    cma
                    inr a
@positive:          adi 8*2
                    lxi h,voice_shift
                    add m
@octave:            adi 7*2                       ; слишком низко - на октаву выше
                    jm @octave
                    lxi h,scale
                    call add_hl_a
                    inx h
                    mov a,m                       ; номер ступени в гамме, 0 - до
                    dcx h
                    sta scale_letter
                    xthl                          ; HL - нота, на стеке - место в scale
                    mvi a,rest
                    cmp h
                    jz @rest
                    ana h                         ; знаки альтерации
                    push psw
                    lda scale_letter
                    lxi h,measure_signs
                    call add_hl_a
                    pop psw
                    cnz set_accidental            ; запомнить до конца такта
                    mov a,m
                    pop h                         ; HL - место в scale
                    add m                         ; полутон
                    mov l,a
                    lda transpose                 ; транспозиция
                    add l
@range:             cpi period_count
                    jc @period
                    ora a
                    jm @up                        ; ниже диапазона
                    sui 24
@up:                adi 12                        ; сдвигать октавами, пока не попадёт в диапазон
                    jmp @range
@period:            lxi h,periods
                    call add_hl_a
                    mov a,m
@store:             stax b
                    inx b
                    pop h                         ; D = длительность
                    xchg
                    ret
@rest:              pop h
@ended:             mvi a,no_tone
                    jmp @store

;-----------------------------------------------------------------------------
; Знак альтерации в (HL): -1, 0 или +1
; A: 40h - бемоль, 10h - бекар, 20h - диез.
; STC: 0466
;-----------------------------------------------------------------------------
set_accidental:     mvi m,-1
                    add a
                    rm                            ; бемоль
                    inr m
                    add a
                    rp                            ; бекар
                    inr m
                    ret

;=============================================================================
; ОПЕРАТОРЫ ПАРТИТУРЫ
;=============================================================================

;-----------------------------------------------------------------------------
; @ и * - басовый и скрипичный ключ
; STC: 046F
;-----------------------------------------------------------------------------
op_bass:            mvi a,minus
                    db 0FEh                         ; CPI 97h: пропустить SUB A
op_treble:          sub a
                    sta clef
                    ret

;-----------------------------------------------------------------------------
; V - номер голоса
; STC: 0477
;-----------------------------------------------------------------------------
op_voice:           call next_hex_digit
                    dcr a
                    cpi 3
                    jnc err_voice
                    add a                         ; смещение в voice_pointers и voice_state
                    sta voice
                    ret

;-----------------------------------------------------------------------------
; ^ - смещение голоса, в ступенях
; STC: 0485
;-----------------------------------------------------------------------------
op_shift:           inx d
                    ldax d
                    mvi b,0
                    call parse_step
                    lda voice
                    lxi h,voice_shifts
                    call add_hl_a
                    mov a,b
                    add a
                    mov m,a
                    rnc                           ; плюс
                    cma
                    inr a
                    mov m,a
                    ret

;-----------------------------------------------------------------------------
; M - новый такт
; STC: 049D
;-----------------------------------------------------------------------------
op_measure:         call end_measure
                    push d
                    lxi d,key_signature           ; знаки при ключе действуют с начала такта
                    lxi h,measure_signs
                    mov b,h
                    mov c,l
                    call copy_up_to
                    pop d
@skip_name:         call next_char                ; имя такта - до пробела
                    jnz @skip_name
                    ret

;-----------------------------------------------------------------------------
; K - знаки при ключе
; STC: 04B4
;-----------------------------------------------------------------------------
op_key:             lxi h,key_signature
                    mvi a,7
                    call clear
                    call next_char
                    rz
                    call hex_digit
                    cpi 8
                    jnc err_key
                    mov b,a
                    inr b
                    inx d
                    ldax d
                    lxi h,sharps
                    mvi c,1
                    cpi '#'
                    jz @set
                    cpi '&'
                    jnz err_key
                    lxi h,flats
                    mvi c,-1
@set:               push d
                    xchg
@next:              dcr b
                    jnz @one
                    pop d
                    ret
@one:               ldax d
                    lxi h,key_signature
                    call add_hl_a
                    mov m,c
                    inx d
                    jmp @next

;-----------------------------------------------------------------------------
; < и > - транспозиция, в полутонах
; STC: 04F4
;-----------------------------------------------------------------------------
op_down:            call next_hex_digit
                    cma
                    inr a
                    jmp set_transpose

op_up:              call next_hex_digit
set_transpose:      sta transpose
                    ret

;-----------------------------------------------------------------------------
; N - какая длительность принята за долю
; tempo_scale = длительность / 12: H - 8, Q - 4, I - 2, S - 1.
; STC: 0503
;-----------------------------------------------------------------------------
op_beat:            call next_char
                    call parse_length
                    jc err_length
                    call third
                    rar
                    rar
                    ani 0Fh
                    sta tempo_scale
                    lhld part_pointer
                    jmp store_tempo

;-----------------------------------------------------------------------------
; = - темп
; STC: 051C
;-----------------------------------------------------------------------------
op_tempo:           call skip_and_parse
                    dcx d
                    mov a,l
                    sta tempo
                    lhld part_pointer
                    inx h
store_tempo:        inx h
                    inx h
                    mov m,a                       ; в описатель текущего параграфа
                    ret

;-----------------------------------------------------------------------------
; Деление без деления
; third:      A/3 как A/4 + A/16 + A/64 + 1
; two_thirds: 2A/3 как A/2 + A/8 + A/32 + 1
; STC: 052C
;-----------------------------------------------------------------------------
third:              rar
two_thirds:         rar
                    ani 7Fh
                    mov b,a
                    rar
                    rar
                    ani 3Fh
                    mov c,a
                    rar
                    rar
                    ani 3Fh
                    add b
                    add c
                    inr a
                    ret

;-----------------------------------------------------------------------------
; / - комментарий до конца строки
; STC: 053E
;-----------------------------------------------------------------------------
op_comment:         inx d
                    ldax d
                    cpi key_enter
                    jnz op_comment
                    dcx d                         ; ВК увидит next_char
                    ret

;-----------------------------------------------------------------------------
; P - начало параграфа
; STC: 0547
;-----------------------------------------------------------------------------
op_part:            call end_part
                    mov b,h
                    mov c,l
                    call part_address
                    shld part_pointer
                    push d                        ; смещение кода от начала объектного файла
                    xchg
                    lhld object_start
                    mov a,c
                    sub l
                    stax d
                    inx d
                    mov a,b
                    sbb h
                    stax d
                    inx d
                    lhld tempo_scale              ; темп - по умолчанию прежний
                    xchg
                    mov m,e
                    inx h
                    mov m,d
                    pop d
                    ret

;-----------------------------------------------------------------------------
; R - повтор параграфа
; Копирует описатель: код параграфа в памяти один.
; STC: 0568
;-----------------------------------------------------------------------------
op_repeat:          call part_address
                    push d
                    mov e,m
                    inx h
                    mov d,m
                    inx h
                    mov c,m
                    inx h
                    mov b,m
                    lhld part_pointer
                    mov m,e
                    inx h
                    mov m,d
                    inx h
                    mov m,c
                    inx h
                    mov m,b
                    mov a,d
                    ora e
                    pop d
                    jz err_repeat                 ; параграф не определён
                    ret

;-----------------------------------------------------------------------------
; HL = описатель параграфа по букве
; STC: 0584
;-----------------------------------------------------------------------------
part_address:       inx d
                    ldax d
                    sui 'A'
                    jc err_repeat
                    cpi 26
                    jnc err_repeat
                    add a
                    add a
                    lhld object_start

;-----------------------------------------------------------------------------
; HL = HL + A
; STC: 0595
;-----------------------------------------------------------------------------
add_hl_a:           add l
                    mov l,a
                    rnc
                    inr h
                    ret

;-----------------------------------------------------------------------------
; Закрыть параграф
; STC: 059A
;-----------------------------------------------------------------------------
end_part:           call end_measure
                    mvi m,end_of_part
                    inx h
                    shld object_pointer
                    ret

;-----------------------------------------------------------------------------
; Конец партитуры
; STC: 05A4
;-----------------------------------------------------------------------------
end_score:          call end_part
                    push h
                    lhld saved_line_number
                    shld edit_line_number
                    xra a
                    sta compiling
                    lhld object_start             ; показать границы объектного кода
                    jmp print_two_words

;-----------------------------------------------------------------------------
; Шестнадцатеричная цифра
; next_hex_digit - из следующего символа, hex_digit - из A.
; STC: 05AE
;-----------------------------------------------------------------------------
next_hex_digit:     call next_char
hex_digit:          cpi '0'
                    jc err_hex
                    cpi '9'+1
                    jc @decimal
                    cpi 'A'
                    jc err_hex
                    cpi 'F'+1
                    jnc err_hex
                    sui 'A'-'9'-1
@decimal:           sui '0'
                    ret

;-----------------------------------------------------------------------------
; Обнулить A байтов от HL (0 - 256 байтов)
; STC: 05CA
;-----------------------------------------------------------------------------
clear:              mvi m,0
                    inx h
                    dcr a
                    jnz clear
                    ret

;-----------------------------------------------------------------------------
; Поиск в таблице: символ (1), значение (1)
; Вход: A - символ, HL - таблица минус 1. Выход: A - значение, CF - нет.
; STC: 05D2
;-----------------------------------------------------------------------------
lookup:             inx h
                    cmp m
                    inx h
                    rc
                    jnz lookup
                    mov a,m
                    ret

;-----------------------------------------------------------------------------
; Длительность: буква, затем . и :
; Выход: CF - это не буква длительности.
; STC: 05DB
;-----------------------------------------------------------------------------
parse_length:       lxi h,lengths-1
                    call lookup
                    rc
                    lxi h,note_length
                    mov m,a
                    inx d
                    ldax d
                    cpi '.'
                    jnz @triplet
                    mov a,m
                    rar                           ; CF = 0 после CPI: A/2 + A
                    add m
                    mov m,a
                    inx d
                    ldax d
@triplet:           cpi ':'
                    mov a,m
                    jnz @done
                    call two_thirds
                    mov m,a
                    inx d
@done:              dcx d
                    cmp a                         ; CF = 0
                    ret

;=============================================================================
; ИСПОЛНЕНИЕ
;=============================================================================

;-----------------------------------------------------------------------------
; Команда P: играть (в статье не описана)
; Готовый код играет, если part_pointer - 1 = file_end, иначе компилирует.
; part_pointer - последний объявленный параграф, поэтому условие верно, только
; если это параграф A. Правку, не изменившую длину текста, P тогда не заметит.
;-----------------------------------------------------------------------------
cmd_play:           push d
                    push h
                    lhld file_start
                    xchg
                    lhld file_end
                    mov a,d
                    cmp h
                    jnz @not_empty
                    mov a,e
                    cmp l
                    jnz @not_empty
                    pop h
                    pop d
                    jmp warm                      ; партитура пуста
@compile:           pop h
                    pop d
                    jmp cmd_run
@not_empty:         xchg
                    lhld part_pointer
                    dcx h                         ; описатель A стоит сразу за признаком конца
                    mov a,h
                    cmp d
                    jnz @compile
                    mov a,l
                    cmp e
                    jnz @compile
                    pop h
                    pop d
                    inx d
                    ldax d
                    cpi key_enter
                    jz play
                    jmp cmd_play                  ; операнды пропустить

;-----------------------------------------------------------------------------
; Исполнение: все параграфы от A до Z
; Экран гаснет: ПДП отнимал бы у процессора такты и сбивал высоту звука.
;-----------------------------------------------------------------------------
play:               push psw
                    mvi a,dma_off
                    sta dma_mode
                    pop psw
                    lhld object_start
                    call operand_or_default       ; операнд - адрес кода
                    shld object_start
                    mvi a,26
                    push psw
                    push h                        ; адрес описателя
                    push h                        ; начало кода: от него считаются смещения
next_part:          pop h
                    pop b
                    pop psw                       ; A - сколько параграфов осталось
                    dcr a
                    jm main
                    push psw
                    mov e,m
                    inx h
                    mov d,m
                    inx h
                    mov a,d                       ; смещение 0 - параграфа нет
                    ora e
                    xchg
                    dad b                         ; DE - код параграфа
                    xchg
                    push b
                    mov c,m                       ; C = tempo_scale
                    inx h
                    mov b,m                       ; B = tempo
                    inx h
                    push h
                    cnz play_part
                    jmp next_part

;-----------------------------------------------------------------------------
; Исполнить параграф
; Вход: DE - код, C - tempo_scale, B - tempo
;
; Код читается командой POP, так что SP указывает на созвучие. Созвучие:
;   +0 длительность (0FFh - конец параграфа)
;   +1, +2, +3 периоды голосов 1, 2, 3 (0FFh - голос молчит)
;
; Регистры в цикле tone_loop:
;   D, C, B - счётчики голосов 1, 2, 3     E - длительность
;   HL      - ходит по байтам +1..+3       A - темп
;   SP      - refresh_pointer
; Счётчики B, C, D между созвучиями не сбрасываются.
; STC: 062A
;-----------------------------------------------------------------------------
play_part:          lxi h,0
                    dad sp
                    shld saved_sp
                    xchg
                    sphl
                    mov a,c
                    sta tone_scale+1
                    mov a,b
                    sta tone_tempo+1
next_chord:         pop h                         ; L - длительность, H - период голоса 1
                    mov a,l
                    cpi end_of_part
                    jz part_done
                    sta tone_duration+1
                    mvi a,op_jnz                  ; голос звучит: переход по "счётчик не 0"
                    inr h
                    jnz @voice1
                    inr a                         ; голос молчит: JNZ (C2h) -> JMP (C3h)
@voice1:            sta tone_jump1
                    pop h                         ; L - голос 2, H - голос 3
                    mvi a,op_jnz
                    inr l
                    jnz @voice2
                    inr a
@voice2:            sta tone_jump2
                    mvi a,op_jnz
                    inr h
                    jnz @voice3
                    inr a
@voice3:            sta tone_jump3
                    lxi h,-2
                    dad sp
                    shld chord_pointer            ; HL - период голоса 2
                    lxi h,0
                    dad sp
                    shld next_chord_pointer       ; следующее созвучие
                    lxi sp,refresh_pointer        ; SP нужен для XTHL
                    lhld chord_pointer
tone_scale:         mvi a,0                       ; операнд = tempo_scale
scale_loop:         sta tone_scale_left+1
tone_duration:      mvi e,0                       ; операнд = длительность
tone_tempo:         mvi a,0                       ; операнд = tempo

;-----------------------------------------------------------------------------
; Генератор трёх голосов
; Один проход - 144 такта (81 мкс при 1,78 МГц). Каждый голос уменьшает свой
; счётчик; дойдя до нуля, даёт на выходе INTE импульс длиной 21 такт
; (12 мкс) и загружает период заново. У каждого голоса своё место в проходе,
; импульсы не накладываются и складываются уже в аналоговом тракте.
; STC: 067F
;-----------------------------------------------------------------------------
tone_loop:          inx h                         ; 5   HL -> период голоса 3
                    dcr b                         ; 5
tone_jump3:         jnz @voice2                   ; 10  JNZ или JMP, если голос молчит
                    ei                            ; 4   начало импульса голоса 3
                    mov b,m                       ; 7
@voice2:            dcx h                         ; 5   HL -> период голоса 2
                    dcr c                         ; 5
                    di                            ; 4   конец импульса голоса 3; флаги не меняет
tone_jump2:         jnz @voice1                   ; 10
                    ei                            ; 4   начало импульса голоса 2
                    mov c,m                       ; 7
@voice1:            dcx h                         ; 5   HL -> период голоса 1
                    dcr d                         ; 5
                    di                            ; 4   конец импульса голоса 2
tone_jump1:         jnz @refresh                  ; 10
                    ei                            ; 4   начало импульса голоса 1
                    mov d,m                       ; 7
@refresh:           inx h                         ; 5   HL снова у голоса 2
                    dcr a                         ; 5   темп
                    di                            ; 4   конец импульса голоса 1
                    xthl                          ; 18  регенерация ОЗУ вместо выключенного ПДП:
                    mov h,m                       ; 7   чтение по адресу refresh_pointer
                    inr l                         ; 5   следующая строка матрицы
                    xthl                          ; 18
                    ana a                         ; 4   флаг Z от DCR A испорчен командой INR L
                    jnz tone_loop                 ; 10
                    dcr e
                    jnz tone_tempo
tone_scale_left:    mvi a,0                       ; операнд = сколько проходов осталось
                    dcr a
                    jnz scale_loop
                    lhld next_chord_pointer       ; следующее созвучие
                    sphl
                    jmp next_chord

part_done:          lhld saved_sp
                    sphl
                    ret

                    db 0,0,0,0,0,0,0,0              ; не используется

; Переменные. В файле на их месте остался обрывок исходного текста автора:
; <TAB>L06DE<TAB>;<ВК><ПС><TAB>
tape_checksum:      db 9,"L"
tape_length:        db "06"
                    db "D"                          ; не используется
chord_pointer:      db "E",9
next_chord_pointer: db ";",0Dh
refresh_pointer:    db 0Ah,9

;=============================================================================
; МАГНИТОФОН
;=============================================================================

;-----------------------------------------------------------------------------
; Вывод партитуры на ленту
; Формат: 280h нулей, E6h, контрольная сумма (2), длина (2), текст.
; Слова - младшим байтом вперёд.
;-----------------------------------------------------------------------------
tape_save:          call crlf
                    lhld file_start
                    xchg
                    lhld file_end
                    inx h
                    call checksum
                    shld tape_checksum
                    lhld file_start
                    xchg
                    lhld file_end
                    inx h
                    mov a,l
                    sub e
                    mov l,a
                    mov a,h
                    sbb d
                    mov h,a
                    shld tape_length
                    lxi h,280h
@leader:            mvi c,0
                    call mon_tape_out
                    dcx h
                    mov a,h
                    ora l
                    jnz @leader
                    mvi c,sync_byte
                    call mon_tape_out
                    lhld tape_checksum
                    mov c,l
                    call mon_tape_out
                    mov c,h
                    call mon_tape_out
                    lhld tape_length
                    mov c,l
                    call mon_tape_out
                    mov c,h
                    call mon_tape_out
                    xchg
                    lhld file_start
@byte:              mov c,m
                    call mon_tape_out
                    inx h
                    dcx d
                    mov a,d
                    ora e
                    jnz @byte
                    lxi h,verify_text
                    call print_z                  ; проверить запись?
                    call mon_getc
                    ani 7Fh
                    cpi 'N'
                    rz
                    call crlf
                    lxi h,prepare_text
                    call print_z                  ; подготовить магнитофон
                    call mon_getc
                    call crlf
                    lhld tape_checksum
                    mvi a,search_sync
                    call mon_tape_in
                    cmp l
                    jnz @bad
                    call tape_read
                    cmp h
                    jnz @bad
                    lhld tape_length
                    call tape_read
                    cmp l
                    jnz @bad
                    call tape_read
                    cmp h
                    jnz @bad
                    xchg
                    lhld file_start
@compare:           call tape_read
                    cmp m
                    jnz @bad
                    inx h
                    dcx d
                    mov a,d
                    ora e
                    jnz @compare
                    ret
@bad:               lxi h,verify_error_text
                    call print_z
                    ret

;-----------------------------------------------------------------------------
; Байт с ленты, без поиска синхробайта
;-----------------------------------------------------------------------------
tape_read:          mvi a,no_search
                    jmp mon_tape_in

;-----------------------------------------------------------------------------
; Контрольная сумма: HL = сумма байтов от DE до HL-1
;-----------------------------------------------------------------------------
checksum:           lxi b,0
@byte:              ldax d
                    add c
                    mov c,a
                    mvi a,0
                    adc b
                    mov b,a
                    inx d
                    mov a,d
                    cmp h
                    jnz @byte
                    mov a,e
                    cmp l
                    jnz @byte
                    mov l,c
                    mov h,b
                    ret

;-----------------------------------------------------------------------------
; Печать строки до нуля
;-----------------------------------------------------------------------------
print_z:            mov a,m
                    ora a
                    rz
                    mov c,m
                    call mon_putc
                    inx h
                    jmp print_z

;-----------------------------------------------------------------------------
; Перевод строки
;-----------------------------------------------------------------------------
crlf:               mvi c,0Dh
                    call mon_putc
                    mvi c,0Ah
                    jmp mon_putc

;-----------------------------------------------------------------------------
; Ввод партитуры с ленты
;-----------------------------------------------------------------------------
tape_load:          call crlf
                    mvi a,search_sync
                    call mon_tape_in
                    mov l,a
                    call tape_read
                    mov h,a
                    shld tape_checksum
                    call tape_read
                    mov l,a
                    call tape_read
                    mov h,a
                    shld tape_length
                    xchg
                    lhld file_start
@byte:              call tape_read
                    mov m,a
                    inx h
                    dcx d
                    mov a,d
                    ora e
                    jnz @byte
                    lhld file_start
                    xchg
                    lhld tape_length
                    dad d
                    shld file_top
                    dcx h
                    shld file_end
                    inx h
                    call checksum
                    xchg
                    lhld tape_checksum
                    mov a,d
                    cmp h
                    jnz @bad
                    mov a,e
                    cmp l
                    rz
@bad:               lxi h,read_error_text
                    call print_z
                    ret

;=============================================================================
; ТАБЛИЦЫ
;=============================================================================
                    db 0DBh,0FFh                  ; остаток STC: код IN 0FFh, тумблеры темпа

;-----------------------------------------------------------------------------
; Порядок появления диезов и бемолей при ключе
; 0 - до, 1 - ре, ... 6 - си
;-----------------------------------------------------------------------------
sharps:             db 3,0,4,1,5,2,6              ; фа до соль ре ля ми си
flats:              db 6,2,5,1,4,0,3              ; си ми ля ре соль до фа

;-----------------------------------------------------------------------------
; Гамма до мажор: полутон от нижнего до, номер ступени
;-----------------------------------------------------------------------------
scale:              db -1,6                       ; си ниже диапазона
                    db 0,0, 2,1, 4,2, 5,3, 7,4, 9,5, 11,6 ; октава 1
                    db 12,0, 14,1, 16,2, 17,3, 19,4, 21,5, 23,6 ; октава 2
                    db 24,0, 26,1, 28,2, 29,3, 31,4, 33,5, 35,6 ; октава 3, первая ступень - среднее до
                    db 36,0, 38,1, 40,2, 41,3, 43,4, 45,5, 47,6 ; октава 4
                    db 48,0, 50,1                 ; октава 5

;-----------------------------------------------------------------------------
; Периоды: число проходов tone_loop на один импульс
; 0 - это 256. Хроматическая гамма, четыре октавы и два полутона.
;-----------------------------------------------------------------------------
periods:            db 0,241,228,215,203,192,181,171,161,152,144,136 ; октава 1
                    db 128,121,114,107,101,96,90,85,81,76,72,68 ; октава 2
                    db 64,60,57,54,51,48,45,43,40,38,36,34 ; октава 3
                    db 32,30,28,27,25,24,23,21,20,19,18,17 ; октава 4
                    db 16,15,14                   ; октава 5
period_count        equ $-periods

;-----------------------------------------------------------------------------
; Таблицы lookup: символ, значение; по возрастанию символов
;-----------------------------------------------------------------------------
signs:              db '+',0
                    db '-',minus
                    db table_end

accidentals:        db '#',sharp                  ; диез
                    db '%',natural                ; бекар
                    db '&',flat                   ; бемоль
                    db table_end

lengths:            db 'H',60h                    ; 1/2
                    db 'I',18h                    ; 1/8
                    db 'Q',30h                    ; 1/4
                    db 'S',0Ch                    ; 1/16
                    db 'T',6                      ; 1/32
                    db 'W',0C0h                   ; целая
                    db 'X',3                      ; 1/64
                    db table_end

;-----------------------------------------------------------------------------
; Таблицы dispatch: символ, адрес; по возрастанию символов
;-----------------------------------------------------------------------------
commands:           db 'A'   / dw cmd_auto
                    db 'D'   / dw cmd_delete
                    db 'E'   / dw cmd_edit
                    db 'G'   / dw cmd_get
                    db 'L'   / dw cmd_list
                    db 'M'   / dw cmd_menu
                    db 'N'   / dw cmd_new
                    db 'P'   / dw cmd_play
                    db 'R'   / dw cmd_run
                    db 'S'   / dw cmd_score
                    db 'V'   / dw cmd_verify
                    db 'W'   / dw cmd_write
                    db table_end

operators:          db '$'   / dw op_rest
                    db '*'   / dw op_treble
                    db '/'   / dw op_comment
                    db '<'   / dw op_down
                    db '='   / dw op_tempo
                    db '>'   / dw op_up
                    db '@'   / dw op_bass
                    db 'K'   / dw op_key
                    db 'M'   / dw op_measure
                    db 'N'   / dw op_beat
                    db 'P'   / dw op_part
                    db 'R'   / dw op_repeat
                    db 'V'   / dw op_voice
                    db '^'   / dw op_shift
                    db table_end
                    db table_end

;=============================================================================
; СООБЩЕНИЯ
;=============================================================================
message_marks:      db " ++ ",text_end
short_line_text:    ; ++ ОШИБКА РЕДАКТИРОВАНИЯ ++
                    db "++ o{ibka redaktirowaniq ++",0FFh

err_no_line:        call error_no_line
                    db "stroka otsutstwuet",0FFh  ; СТРОКА ОТСУТСТВУЕТ
err_hex:            call error
                    ; ОШИБКА ШЕСТНАДЦАТЕРИЧНОГО НОМЕРА
                    db "o{ibka {estnadcateri~nogo nomera",0FFh
err_memory:         call error
                    ; ПРЕВЫШЕН РАЗМЕР ПАМЯТИ
                    db "prewy{en razmer pamqti",0FFh
err_syntax:         call error
                    ; ОШИБКА СИНТАКСИСА ПАРТИТУРЫ
                    db "o{ibka sintaksisa partitury",0FFh
err_notes:          call error
                    db "32 noty na golos",0FFh    ; 32 НОТЫ НА ГОЛОС
err_voice:          call error
                    ; МНОГО ГОЛОСОВ (3-MAКСИМУМ)
                    db "mnogo golosow (3-MAksimum)",0FFh
err_key:            call error
                    ; ДОПУСТИМЫЕ КЛАВИШИ 0-7
                    db "dopustimye klawi{i 0-7",0FFh
err_length:         call error
                    ; НЕПРАВЕЛЬНЫЕ ВРЕМЕННЫЕ ПАРАМЕТЫ
                    db "neprawelxnye wremennye paramety",0FFh
err_repeat:         call error
                    ; ОШИБКА ПОВТОРА ( A-Z )
                    db "o{ibka powtora ( A-Z )",0FFh

menu_text:          ; * ПЕРЕЧЕНЬ КОМАНД СИСТЕМЫ *
                    db 1Fh,"        * pere~enx komand sistemy *",0Dh,0Ah,0Dh,0Ah,0Dh,0Ah
                    ; A -- АВТОНУМЕРАЦИЯ СТРОК ВКЛ-ВЫКЛ
                    db "A -- awtonumeraciq strok wkl-wykl",0Dh,0Ah
                    ; D XXXX (YYYY) -- УДАЛЕНИЕ СТРОК С XXXX ПО YYYY
                    db "D  XXXX (YYYY) -- udalenie strok s XXXX po YYYY",0Dh,0Ah
                    ; E (XXXX) -- РЕДАКТИРОВАНИЕ СТРОКИ С НОМЕРОМ XXXX
                    db "E (XXXX) -- redaktirowanie stroki s nomerom XXXX",0Dh,0Ah
                    ; G -- ВВОД ПАРТИТУРЫ С МАГНИТОФОНА
                    db "G       -- wwod partitury s magnitofona ",0Dh,0Ah
                    ; L (XXXX) (YYYY) -- ПРОСМОТР ПАРТИТУРЫ С XXXX ПО YYYY
                    db "L (XXXX) (YYYY) -- prosmotr partitury s XXXX po YYYY",0Dh,0Ah
                    ; M -- КРАТКАЯ СПРАВКА ПО КОМАНДАМ
                    db "M        -- kratkaq sprawka po komandam",0Dh,0Ah
                    ; N -- НАЧАТЬ НОВУЮ ПАРТИТУРУ
                    db "N        -- na~atx nowu` partituru  ",0Dh,0Ah
                    ; R -- КОМПИЛЯЦИЯ + ИГРА ПАРТИИ
                    db "R        -- kompilqciq + igra partii",0Dh,0Ah
                    ; V -- СПРАВКА О РАЗМЕРЕ ПАРТИТУРЫ
                    db "V        -- sprawka o razmere partitury",0Dh,0Ah
                    ; W -- ЗАПИСЬ ПАРТИТУРЫ НА МАГНИТОФОН
                    db "W        -- zapisx partitury na magnitofon",0Dh,0Ah,0

edit_help_text:     ; РЕДАКТИРОВАНИЕ СТРОКИ
                    db "        redaktirowanie stroki",0Dh,0Ah
                    db "        ---------------------",0Dh,0Ah,0Dh,0Ah,0Dh,0Ah
                    ; КУРСОР ВЛЕВО - УС+H , <---
                    db " kursor wlewo     - us+H , <---",0Dh,0Ah,0Dh,0Ah
                    ; КУРСОР ВПРАВО - УС+X , --->
                    db " kursor wprawo    - us+X , --->",0Dh,0Ah,0Dh,0Ah
                    ; УДАЛИТЬ СИМВОЛ - УС+D
                    db " udalitx simwol   - us+D",0Dh,0Ah,0Dh,0Ah
                    ; ВСТАВКА ВКЛ-ВЫКЛ - УС+I
                    db " wstawka wkl-wykl - us+I",0Dh,0Ah,0Dh,0Ah
                    ; КОНЕЦ РЕДАКТИРОВАНИЯ - <ВК>
                    db " konec redaktirowaniq   -  <wk>",0

insert_text:        ; ** ВСТАВКА ВКЛЮЧЕНА **
                    db "** wstawka wkl`~ena ** ",0
blank_text:         ds 52 (20h)
                    db 0

edit_cursor:        dw 0                          ; L - столбец, H - строка экрана (10h)
edit_char:          db 0                          ; набранный символ
insert_mode:        db insert_off

prepare_text:       ; ПОДГОТОВТЕСЬ К ПРОВЕРКЕ, НАЖМИТЕ <ВК>
                    db "podgotowtesx k prowerke, navmite <wk>",0
read_error_text:    db "o{ibka ~teniq",0Dh,0Ah,0  ; ОШИБКА ЧТЕНИЯ
verify_error_text:  ; ОШИБКА ПРОВЕРКИ КАЧЕСТВА ЗАПИСИ
                    db "o{ibka prowerki ka~estwa zapisi",0Dh,0Ah,0
verify_text:        ; ПРОВЕРЯТЬ КАЧЕСТВО ЗАПИСИ (Y/N) ?
                    db "prowerqtx ka~estwo zapisi (Y/N) ? ",0

title_text:         ; * МУЗЫКАЛЬНАЯ СИСТЕМА МС 3.2 *
                    db 1Fh,"* muzykalxnaq sistema     ms 3.2 *",0Dh,0Ah,0Dh,0Ah
                    db "swobodnaq pamqtx:  ",0    ; СВОБОДНАЯ ПАМЯТЬ:
                    db "ALAN 1987"                ; не печатается
line_length:        db 0                          ; длина строки, как в партитуре
line_buffer:        db 0                          ; строка с клавиатуры, до 73 байтов

; Дальше в буфере - снова обрывок исходного текста автора. Метки вида L06AC
; и пустые комментарии ставит дизассемблер.
                    db 9,"JMP",9,"MONIT",0Dh,0Ah
                    db 9,";",0Dh,0Ah
                    db 9,";",0Dh,0Ah
                    db " L06AC:",9,"MOV",9,"A,B",0Dh,0Ah
                    db 9,"CMP",9,"D",0Dh,0Ah
                    db 9,"JNZ",9,"L06B4",9,";",0Dh,0Ah
                    db 9,"MOV",9,"A,C",0Dh,0Ah
                    db 9,"CM"

file_start:         dw 0                          ; начало партитуры
file_end:           dw 0                          ; адрес признака конца партитуры
operand1:           dw 0                          ; операнды команды
operand2:           dw 0
edit_line_number:   dw 0                          ; компилируемая или редактируемая строка
saved_line_number:  dw 0                          ; она же до компиляции
last_line:          db 0                          ; последний просмотренный номер; старший байт
                                                  ; уже за концом файла

;=============================================================================
; ПЕРЕМЕННЫЕ ЗА КОНЦОМ ФАЙЛА
;=============================================================================
saved_sp            equ last_line+2               ; SP на время исполнения параграфа
error_line          equ last_line+4               ; строка для печати при ошибке
part_pointer        equ last_line+6               ; описатель текущего параграфа
object_start        equ last_line+8               ; объектный код: таблица параграфов
object_pointer      equ last_line+10              ; конец объектного кода
voice_pointers      equ last_line+12              ; места трёх голосов в буферах
file_top            equ last_line+18              ; только записывается
stages              equ last_line+20              ; оставшиеся этапы: 2 - компиляция, 1 - исполнение
compiling           equ last_line+21              ; 1 - идёт компиляция
auto_mode           equ last_line+22              ; 0FFh - автонумерация
compiler_state      equ last_line+23              ; отсюда 25 байтов обнуляет compile

tempo_scale         equ compiler_state+0          ; длительность доли / 12
tempo               equ compiler_state+1          ; темп, операнд "="
scale_letter        equ compiler_state+2          ; номер ступени в гамме
note_length         equ compiler_state+3          ; текущая длительность
voice_shift         equ compiler_state+4          ; смещение ключа, рабочая копия
voice               equ compiler_state+5          ; номер голоса * 2: 0, 2, 4
voice_shifts        equ compiler_state+6          ; смещения ключей (^) трёх голосов, через байт
clef                equ compiler_state+7          ; 0 - скрипичный ключ, 80h - басовый
transpose           equ compiler_state+9          ; транспозиция, полутоны
key_signature       equ compiler_state+11         ; знаки при ключе для ступеней до-си
measure_signs       equ compiler_state+18         ; то же с учётом знаков в такте
voice_buffers       equ compiler_state+25         ; три буфера по voice_buffer_size

compiler_state_size equ voice_buffers-compiler_state

                    end
